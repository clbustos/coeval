require 'simple_xlsx_reader'
require 'caxlsx'

module Coeval
  class CriteriaWorkbook
    REQUIRED_HEADERS = %w[criterio_id points description].freeze
    HEADERS = (REQUIRED_HEADERS + %w[criterio_nombre criterion_type]).freeze

    class InvalidWorkbook < StandardError
      attr_reader :key, :row

      def initialize(key, row = nil)
        super(key.to_s)
        @key = key
        @row = row
      end
    end

    def self.export
      package = Axlsx::Package.new
      levels_by_criterion = CriterionLevel.reverse_order(:points).all.group_by(&:criterion_id)
      package.workbook.add_worksheet(name: 'Rubrica', escape_formulas: true) do |sheet|
        sheet.add_row HEADERS
        Criterion.order(:id).each do |criterion|
          levels = levels_by_criterion.fetch(criterion.id, [nil])
          levels.each do |level|
            sheet.add_row [criterion.id, level&.points, level&.description, criterion.name, criterion.criterion_type],
              types: %i[string integer string string string]
          end
        end
      end
      package.to_stream
    end

    def self.import(file)
      new.import(file)
    end

    def import(file)
      criteria = parse(file)
      $db.transaction do
        criteria.each { |id, data| store_criterion(id, data) }
      end
      [criteria.size, criteria.values.sum { |data| data[:levels].size }]
    rescue Sequel::UniqueConstraintViolation
      raise InvalidWorkbook.new(:Criteria_import_duplicate)
    end

    private

    def read_rows(file)
      raise InvalidWorkbook.new(:Criteria_import_choose_file) unless file

      begin
        sheets = SimpleXlsxReader.parse(file).sheets
        sheet = sheets.find { |item| item.name == 'Rubrica' } || sheets.first
        sheet&.rows&.to_a || []
      rescue StandardError
        # The XLSX reader can raise different ZIP, XML and cell errors for malformed uploads.
        raise InvalidWorkbook.new(:Criteria_import_invalid_file)
      end
    end

    def parse(file)
      rows = read_rows(file)
      headers = Array(rows.shift).map { |cell| cell.to_s.strip.downcase }
      unless REQUIRED_HEADERS.all? { |key| headers.include?(key) } &&
          HEADERS.none? { |key| headers.count(key) > 1 }
        raise InvalidWorkbook.new(:Criteria_import_headers)
      end

      criteria = {}
      rows.each.with_index(2) do |row, number|
        next if row.all? { |cell| cell.to_s.strip.empty? }

        cells = headers.zip(row).to_h
        id = text(cells['criterio_id'])
        raise InvalidWorkbook.new(:Criterion_invalid_id, number) unless id && id.length <= 50

        data = criteria[id] ||= { row: number, levels: {} }
        read_metadata(data, :name, text(cells['criterio_nombre']), number)
        read_metadata(data, :type, text(cells['criterion_type']), number)
        read_level(data[:levels], cells['points'], cells['description'], number)
      end
      criteria
    end

    def text(value)
      value = value.to_i if value.is_a?(Float) && value.finite? && value == value.to_i
      value = value.to_s.strip
      value unless value.empty?
    end

    def read_metadata(data, key, value, row)
      return unless value

      if data[key] && data[key] != value
        raise InvalidWorkbook.new(:Criteria_import_conflicting_metadata, row)
      end
      data[key] = value
    end

    def read_level(levels, raw_points, raw_description, row)
      raw_points = text(raw_points)
      description = raw_description.to_s
      return if raw_points.nil? && description.strip.empty?

      points = CriterionLevel.parse_points(raw_points) if raw_points
      if !points || description.bytesize > 65_535
        raise InvalidWorkbook.new(:Criteria_import_invalid_level, row)
      end
      if levels.key?(points)
        raise InvalidWorkbook.new(:Criterion_level_duplicate_points, row)
      end
      levels[points] = raw_description.nil? ? nil : description
    end

    def store_criterion(id, data)
      criterion = Criterion.where(id: id).for_update.first
      if (criterion && criterion.id != id) || (!criterion && !Criterion.valid_identifier?(id))
        raise InvalidWorkbook.new(:Criterion_invalid_id, data[:row])
      end

      name = data[:name] || id.tr('_', ' ')
      type = data[:type] || (criterion ? criterion.criterion_type : 'ordered_levels')
      if name.length > 255 || (!Criterion::TYPES.include?(type) && type != criterion&.criterion_type)
        raise InvalidWorkbook.new(:Criterion_invalid, data[:row])
      end
      if criterion && type != criterion.criterion_type && Criterion.has_responses?(criterion_id: id)
        raise InvalidWorkbook.new(:Criterion_type_in_use, data[:row])
      end

      criterion ||= Criterion.new(id: id)
      criterion.set(name: name, criterion_type: type).save_changes
      data[:levels].each do |points, description|
        level = CriterionLevel[criterion_id: id, points: points] ||
          CriterionLevel.new(criterion_id: id, points: points)
        level.set(description: description).save_changes
      end
    end
  end
end

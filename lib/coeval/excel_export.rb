require_relative 'grading_system'
require_relative 'group_products'

module Coeval
  module ExcelExport
    module_function

    def peer_assessment(assessment, team_ids: nil)
      require 'caxlsx'

      response_details = assessment.response_detail_student
      response_details = response_details.where(team_id: team_ids) unless team_ids.nil?
      rows = response_details.all
      teams = Team.where(id: rows.map { |row| row[:team_id] }.uniq).to_hash(:id, :name)
      students = User.where(id: rows.map { |row| row[:student_id] }.uniq).to_hash(:id, :name)
      grading_system = GradingSystem.new(assessment)
      package = Axlsx::Package.new
      workbook = package.workbook
      header_style = workbook.styles.add_style(fg_color: '0000FF', sz: 12, alignment: { horizontal: :center })
      columns = %i[Team Student Response_count Completion Average_partial Average_total Grade_partial Grade_total]

      workbook.add_worksheet(name: I18n.t('Results')) do |sheet|
        sheet.add_row columns.map { |column| I18n.t(column) }, style: [header_style] * columns.size
        rows.each do |row|
          partial = row[:response_avg_partial_total]
          total = row[:response_avg_total]
          sheet.add_row [
            teams[row[:team_id]],
            students[row[:student_id]],
            row[:n_responses_total],
            row[:avg_perc_complete].to_i,
            partial.nil? ? '--' : (partial * 100.0).to_i,
            total.nil? ? '--' : (total * 100.0).to_i,
            grading_system.grade(partial) || '--',
            grading_system.grade(total) || '--'
          ]
        end
      end

      package.to_stream
    end

    def group_product_assessment(assessment)
      require 'caxlsx'

      group_products = GroupProducts.new(assessment)
      package = Axlsx::Package.new
      workbook = package.workbook
      percentage = workbook.styles.add_style(format_code: '0.00"%"')
      grade_style = workbook.styles.add_style(format_code: '0.0')
      columns = GroupProducts::WEIGHT_COLUMNS.keys
      criteria, reviews, answers = $db.transaction do
        reviews = group_products.reviews.all
        [assessment.criteria_structure, reviews.group_by { |review| review[:team_id] },
         group_products.response_values(reviews.map { |review| review[:id] })]
      end

      workbook.add_worksheet(name: I18n.t(:Results), escape_formulas: true) do |sheet|
        sheet.add_row [I18n.t(:Team), *columns.map { |role| I18n.t("group_product_weight_roles.#{role}") },
                       I18n.t(:Product_weighted_average), I18n.t(:Grade_total)]
        group_products.teams.each do |team_id, team|
          averages, weighted = group_products.team_result(criteria, reviews.fetch(team_id, []), answers)
          grade = group_products.grade_for(weighted)
          percentages = (averages.values_at(*columns) + [weighted]).map do |value|
            (value * 100).to_f if value
          end
          sheet.add_row [team[:name], *percentages, grade],
                        types: [:string, :float, :float, :float, :float, :float],
                        style: [nil, percentage, percentage, percentage, percentage, grade_style]
        end
      end

      package.to_stream
    end
  end
end

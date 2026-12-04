require_relative '../../lib/coeval/criteria_workbook'

helpers do
  def admin_criterion_path(criterion)
    "/admin/criteria/#{Rack::Utils.escape_path(criterion.id)}"
  end

  def admin_criterion(id)
    Criterion[id] || halt(404)
  end

  def admin_criterion_level(criterion, value)
    points = CriterionLevel.parse_points(value) || halt(404)
    CriterionLevel[criterion_id: criterion.id, points: points] || halt(404)
  end

  def criterion_in_use?(criterion)
    AssessmentCriterion.where(criterion_id: criterion.id).any? ||
      Criterion.has_responses?(criterion_id: criterion.id)
  end

  def level_has_responses?(level)
    Criterion.has_responses?(criterion_id: level.criterion_id, response_value: level.points.to_s)
  end

  def render_criterion_form(criterion, values = criterion.values)
    @criterion = criterion
    @values = values
    @levels = CriterionLevel.where(criterion_id: criterion.id).reverse_order(:points).all unless criterion.new?
    haml :'admin/criterion_edit', escape_html: false
  end

  def save_admin_criterion(criterion)
    values = { name: params['name'].to_s.strip, criterion_type: params['criterion_type'].to_s }
    values[:id] = params['criterion_id'].to_s.strip if criterion.new?
    valid_type = Criterion::TYPES.include?(values[:criterion_type]) ||
      (!criterion.new? && values[:criterion_type] == criterion.criterion_type.to_s)

    if values[:name].empty? || values[:name].length > 255 || !valid_type
      @error = :Criterion_invalid
    elsif criterion.new? && !Criterion.valid_identifier?(values[:id])
      @error = :Criterion_invalid_id
    elsif !criterion.new? && values[:criterion_type] != criterion.criterion_type.to_s &&
        Criterion.has_responses?(criterion_id: criterion.id)
      @error = :Criterion_type_in_use
    end

    if @error
      status 422
      return render_criterion_form(criterion, values)
    end

    unless criterion.new?
      # Preserve the stored type for legacy criteria whose type is NULL.
      values.delete(:criterion_type) if values[:criterion_type] == criterion.criterion_type.to_s
    end
    criterion.set(values).save
    redirect "#{admin_criterion_path(criterion)}/edit"
  rescue Sequel::UniqueConstraintViolation
    @error = :Criterion_duplicate_id
    status 422
    render_criterion_form(criterion, values)
  end

  def render_level_form(criterion, level, values = level.values)
    @criterion = criterion
    @level = level
    @values = values
    haml :'admin/criterion_level_edit', escape_html: false
  end

  def save_admin_level(criterion, level)
    raw_points = params['points'].to_s.strip
    points = CriterionLevel.parse_points(raw_points)
    description = params['description'].to_s.strip
    existing = !level.new?

    if !points || description.empty? || description.bytesize > 65_535
      @error = :Criterion_level_invalid
    elsif existing && points != level.points && level_has_responses?(level)
      @error = :Criterion_level_in_use
    else
      begin
        if existing
          CriterionLevel.where(criterion_id: criterion.id, points: level.points)
            .update(points: points, description: description)
        else
          CriterionLevel.create(criterion_id: criterion.id, points: points, description: description)
        end
      rescue Sequel::UniqueConstraintViolation
        @error = :Criterion_level_duplicate_points
      end
    end

    if @error
      status 422
      return render_level_form(criterion, level, points: raw_points, description: description)
    end

    redirect "#{admin_criterion_path(criterion)}/edit"
  end
end

before %r{/admin/criteria(?:/.*)?} do
  halt_unless_auth('user_admin')
end

get '/admin/criteria' do
  @criteria = Criterion.order(:name, :id).all
  haml :'admin/criteria', escape_html: false
end

get '/admin/criteria/export' do
  content_type 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
  attachment 'criterios.xlsx'
  Coeval::CriteriaWorkbook.export.string
end

post '/admin/criteria/import' do
  upload = params['file']
  file = upload[:tempfile] if upload.is_a?(Hash)
  criteria, levels = Coeval::CriteriaWorkbook.import(file)
  add_message(t(:Criteria_import_success, criteria: criteria, levels: levels), :success)
  redirect '/admin/criteria'
rescue Coeval::CriteriaWorkbook::InvalidWorkbook => error
  @import_error = t(error.key)
  @import_row = error.row
  @criteria = Criterion.order(:name, :id).all
  status 422
  haml :'admin/criteria', escape_html: false
end

get '/admin/criteria/new' do
  render_criterion_form(Criterion.new(criterion_type: 'ordered_levels'))
end

post '/admin/criteria/new' do
  save_admin_criterion(Criterion.new)
end

get '/admin/criteria/:id/edit' do |id|
  render_criterion_form(admin_criterion(id))
end

post '/admin/criteria/:id/edit' do |id|
  save_admin_criterion(admin_criterion(id))
end

post '/admin/criteria/:id/delete' do |id|
  criterion = admin_criterion(id)
  begin
    $db.transaction do
      if criterion_in_use?(criterion)
        add_message(t(:Criterion_in_use), :error)
      else
        CriterionLevel.where(criterion_id: criterion.id).delete
        criterion.delete
      end
    end
  rescue Sequel::ForeignKeyConstraintViolation
    add_message(t(:Criterion_in_use), :error)
  end
  redirect '/admin/criteria'
end

get '/admin/criteria/:id/levels/new' do |id|
  render_level_form(admin_criterion(id), CriterionLevel.new)
end

post '/admin/criteria/:id/levels/new' do |id|
  save_admin_level(admin_criterion(id), CriterionLevel.new)
end

get '/admin/criteria/:id/levels/:level_points/edit' do |id, points|
  criterion = admin_criterion(id)
  render_level_form(criterion, admin_criterion_level(criterion, points))
end

post '/admin/criteria/:id/levels/:level_points/edit' do |id, points|
  criterion = admin_criterion(id)
  save_admin_level(criterion, admin_criterion_level(criterion, points))
end

post '/admin/criteria/:id/levels/:level_points/delete' do |id, points|
  criterion = admin_criterion(id)
  level = admin_criterion_level(criterion, points)
  if level_has_responses?(level)
    add_message(t(:Criterion_level_in_use), :error)
  else
    level.delete
  end
  redirect "#{admin_criterion_path(criterion)}/edit"
end

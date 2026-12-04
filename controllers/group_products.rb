require 'securerandom'
require_relative '../lib/coeval/group_products'

helpers do
  def group_product_manager?(course)
    user = User[session['user_id']] if session['user']
    user && user[:active] && (user[:role_id] == 'administrator' ||
      (user[:id] == course[:teacher_id] && auth_to('assessment_admin')))
  end

  def group_product_token
    session['group_product_csrf'] ||= SecureRandom.hex(32)
  end

  def validate_group_product_token!
    token = session['group_product_csrf']
    halt 403 unless token && Rack::Utils.secure_compare(token, params['_csrf'].to_s)
  end

  def load_group_products(id, preview_student: nil)
    @assessment = Assessment[id]
    halt 404 unless @assessment && @assessment[:product_assessment]

    @product_course = @assessment.course
    @product_user = User[session['user_id']] if session['user']
    halt 403 unless @product_user && @product_user[:active]

    @product_manager = group_product_manager?(@product_course)
    halt 403 if preview_student && !@product_manager
    @product_user = preview_student if preview_student
    @product_manager = false if preview_student
    halt 403 unless preview_student || @product_manager || (@assessment[:active] && @product_course[:active])

    @group_products = Coeval::GroupProducts.new(@assessment)
    @product_base = "/assessment/#{@assessment[:id]}/products"
    can_evaluate = if preview_student
                     preview_student.authorizations.any? { |authorization| authorization.id == 'assessment_evaluate' }
                   else
                     auth_to('assessment_evaluate')
                   end
    @my_teams = if can_evaluate &&
                   StudentCourse[course_id: @product_course[:id], student_id: @product_user[:id]]
                  @group_products.teams_for(@product_user[:id])
                else
                  []
                end
    @external_teams = @group_products.external_team_ids(@product_user[:id])
    @staff_teams = @group_products.staff_team_ids(@product_user[:id])
    halt 403 unless preview_student || @product_manager || @my_teams.any? || @external_teams.any? || @staff_teams.any?
    @peer_targets = @my_teams.empty? ? [] : @group_products.targets_for(@my_teams) - @staff_teams
    @review_targets = @peer_targets | @external_teams | @staff_teams
  end

  def group_product_options
    count = params['product_voter_count'].to_s.strip
    halt 422, 'Ingrese una cantidad de votantes entre 1 y 2147483647 o deje el campo vacío para Todos.' unless
      count.empty? || (count.match?(/\A[0-9]{1,10}\z/) && count.to_i.between?(1, 2_147_483_647))

    { product_voter_count: count.empty? ? nil : count.to_i,
      product_self_evaluation: params['product_self_evaluation'] == '1' }.merge(group_product_weight_options, group_product_delivery_options)
  end

  def group_product_weight_options
    return {} unless params.key?('product_weights')

    raw_weights = params['product_weights']
    columns = Coeval::GroupProducts::WEIGHT_COLUMNS
    halt 422, t(:Group_product_invalid_weights) unless raw_weights.is_a?(Hash) &&
      raw_weights.keys.sort == columns.keys.map(&:to_s).sort

    weights = columns.to_h do |role, column|
      raw = raw_weights[role.to_s].to_s.strip
      weight = BigDecimal(raw) if raw.match?(/\A[0-9]{1,3}(?:\.[0-9]{1,2})?\z/)
      halt 422, t(:Group_product_invalid_weights) unless weight&.between?(0, 100)
      [column, weight]
    end
    halt 422, t(:Group_product_invalid_weights) unless weights.values.sum == 100
    weights
  end

  def group_product_delivery_options
    return {} unless params.key?('product_delivery_mode')

    mode = params['product_delivery_mode']
    halt 422, t(:Group_product_delivery_invalid) unless Coeval::GroupProducts::DELIVERY_MODES.include?(mode)
    { product_delivery_mode: mode }
  end

  def lock_group_product_assessment
    $db.transaction do
      $db[:assessments].where(id: @assessment[:id]).for_update.first
      load_group_products(@assessment[:id])
      yield
    end
  end

  def load_product_rubric
    @product_criteria = @assessment.criteria_structure
    @product_rubric_ready = @product_criteria.any? && @product_criteria.all? do |criterion|
      criterion[:criterion_type] == 'open_ended' || criterion[:levels].any?
    end
  end

  def product_review_answers(criteria, submitted)
    halt 422, t(:Group_product_missing_criteria) if criteria.empty?
    halt 422, t(:Group_product_invalid_answers) unless submitted.is_a?(Hash)

    expected_ids = criteria.map { |criterion| criterion[:criterion_id] }
    halt 422, t(:Group_product_invalid_answers) unless submitted.keys.sort == expected_ids.sort

    criteria.to_h do |criterion|
      id = criterion[:criterion_id]
      raw = submitted[id]
      halt 422, t(:Group_product_invalid_answers) unless raw.is_a?(String)
      answer = raw.strip
      valid = if criterion[:criterion_type] == 'open_ended'
                !answer.empty? && answer.bytesize <= 65_535
              else
                points = CriterionLevel.parse_points(answer)
                answer = points.to_s
                criterion[:levels].any? { |level| level[:points] == points }
              end
      halt 422, t(:Group_product_invalid_answers) unless valid
      [id, answer]
    end
  end

  def write_group_product!(dataset, values, team_id)
    if dataset.empty?
      dataset.insert(values.merge(team_id: team_id))
    else
      dataset.update(values)
    end
  end
end

get '/assessment/:id/products' do |id|
  if params.key?('preview_student')
    @preview_section = params['preview_section']
    halt 404 unless %w[survey feedback].include?(@preview_section)
    assessment = Assessment[id] || halt(404)
    @preview_student = student_for_assessment_preview(assessment, params['preview_student'])
    headers 'Cache-Control' => 'private, no-store'
  end
  load_group_products(id, preview_student: @preview_student)
  @product_task = params['task']
  halt 404 if @product_task && !%w[delivery self_evaluation review feedback assignments].include?(@product_task)
  halt 403 if @product_task == 'assignments' && !@product_manager
  halt 403 if @product_task == 'delivery' && @my_teams.empty? && !@preview_student
  if @preview_student
    @student_view_unavailable = !@preview_student[:active] || !@assessment[:active] || !@product_course[:active] ||
      (@my_teams | @staff_teams | @external_teams).empty?
    if @student_view_unavailable
      halt 200, haml(:'group_products/view', escape_html: true, layout_options: {escape_html: false})
    end
  end
  @products = @group_products.product_metadata
  @product_teams = @group_products.teams
  load_product_rubric
  @waiting_peer_targets = @group_products.all_products_submitted?(@products.keys) ? [] : @peer_targets
  assigned_targets = @review_targets
  self_targets = @peer_targets & @my_teams
  case @product_task
  when 'self_evaluation'
    halt 403 if self_targets.empty?
    @review_targets = self_targets
  when 'review'
    @review_targets -= self_targets
  end
  @my_reviews = @group_products.reviews.where(reviewer_id: @product_user[:id]).to_hash(:team_id)
  @all_reviews_completed = assigned_targets.any? && (assigned_targets - @my_reviews.keys).empty?
  @product_window = @assessment.moment_to_evaluate? && @assessment[:active] && @product_course[:active]
  @results = if @product_task && @product_task != 'feedback'
               []
             elsif @product_manager
               @group_products.reviews.all
             elsif @assessment.feedback_moment?
               @group_products.reviews.where(team_id: @my_teams).all
             else
               []
             end
  if @product_manager
    @pending = @group_products.pending_by_team
    @reviewers = User.where(id: @results.map { |review| review[:reviewer_id] }).to_hash(:id, :name)
    @invitations = $db[:external_evaluator_invitations].where(course_id: @product_course[:id])
                                                        .exclude(user_id: nil).order(:name).all
    @assignments = $db[:external_product_assignments].where(team_id: @group_products.teams.keys).all
    @evaluator_progress = @group_products.evaluator_progress(@results, @invitations, @assignments, @pending)
  end
  @results_by_team = @results.group_by { |review| review[:team_id] }
  review_ids = (@results + @my_reviews.values).map { |review| review[:id] }.uniq
  @responses_by_review = @group_products.response_values(review_ids)
  @locked_products = @group_products.reviews.where(team_id: @my_teams).distinct.select_map(:team_id)
  @weighted_scores = @results_by_team.transform_values do |reviews|
    @group_products.weighted_scores(@product_criteria, reviews, @responses_by_review)
  end
  haml :'group_products/view', escape_html: true, layout_options: {escape_html: false}
end

get '/assessment/:id/products/results.xlsx' do |id|
  load_group_products(id)
  halt 403 unless @product_manager
  require 'caxlsx'

  package = Axlsx::Package.new
  workbook = package.workbook
  percentage = workbook.styles.add_style(format_code: '0.00"%"')
  grade_style = workbook.styles.add_style(format_code: '0.0')
  columns = Coeval::GroupProducts::WEIGHT_COLUMNS.keys
  criteria, reviews, answers = $db.transaction do
    reviews = @group_products.reviews.all
    [@assessment.criteria_structure, reviews.group_by { |review| review[:team_id] },
     @group_products.response_values(reviews.map { |review| review[:id] })]
  end

  workbook.add_worksheet(name: t(:Results), escape_formulas: true) do |sheet|
    sheet.add_row [t(:Team), *columns.map { |role| t("group_product_weight_roles.#{role}") },
                   t(:Product_weighted_average), t(:Grade_total)]
    @group_products.teams.each do |team_id, team|
      averages, weighted = @group_products.team_result(criteria, reviews.fetch(team_id, []), answers)
      grade = @group_products.grade_for(weighted)
      percentages = (averages.values_at(*columns) + [weighted]).map do |value|
        (value * 100).to_f if value
      end
      row = [team[:name], *percentages, grade]
      sheet.add_row row, types: [:string, :float, :float, :float, :float, :float],
                         style: [nil, percentage, percentage, percentage, percentage, grade_style]
    end
  end

  content_type 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
  attachment "resultados_productos_#{@assessment.id}.xlsx"
  headers 'Cache-Control' => 'private, no-store'
  package.to_stream
end

get '/assessment/:id/products/preview/:role' do |id, role|
  halt 404 unless %w[student external teacher].include?(role)
  load_group_products(id)
  halt 403 unless @product_manager

  @product_preview_role = role
  @product_manager = false
  @product_window = true
  @product_teams = {
    'sample-own' => { name: t(:Group_product_preview_own_team) },
    'sample-target' => { name: t(:Group_product_preview_other_team) }
  }
  @my_teams = role == 'student' ? ['sample-own'] : []
  @review_targets = ['sample-target']
  if role == 'student' && @assessment[:product_self_evaluation]
    @review_targets = @my_teams + @review_targets
  end
  @peer_targets = role == 'student' ? @review_targets : []
  @products = @review_targets.to_h do |team_id|
    [team_id, { preview: true, external_url: 'https://example.org/' }]
  end
  @waiting_peer_targets = @locked_products = []
  @my_reviews = @responses_by_review = @results_by_team = {}
  load_product_rubric
  haml :'group_products/view', escape_html: true, layout_options: {escape_html: false}
end

get '/assessment/:id/products/feedback/preview' do |id|
  load_group_products(id)
  halt 403 unless @product_manager

  @product_feedback_preview = true
  @product_manager = false
  @product_criteria = @assessment.criteria_structure
  @product_teams = { 'sample' => { name: t(:Group_product_preview_own_team) } }
  reviews = [
    { id: 'peer', source_team_id: 'other', staff_review: false },
    { id: 'teacher', source_team_id: nil, staff_review: true },
    { id: 'external', source_team_id: nil, staff_review: false }
  ]
  sample_answers = @product_criteria.to_h do |criterion|
    answer = if criterion[:criterion_type] == 'open_ended'
               t(:Group_product_feedback_example)
             else
               criterion[:levels].first&.fetch(:points)&.to_s
             end
    [criterion[:criterion_id], answer]
  end
  @results_by_team = { 'sample' => reviews }
  @responses_by_review = reviews.to_h { |review| [review[:id], sample_answers] }
  @weighted_scores = { 'sample' => @group_products.weighted_scores(@product_criteria, reviews, @responses_by_review) }
  haml :'group_products/feedback_preview', escape_html: true, layout_options: { escape_html: false }
end

post '/assessment/:id/products/settings' do |id|
  validate_group_product_token!
  load_group_products(id)
  halt 403 unless @product_manager
  options = group_product_options
  lock_group_product_assessment { @assessment.update(options) }
  redirect url(@product_base)
end

post '/assessment/:id/products/:team_id/submit' do |id, team_id|
  validate_group_product_token!
  load_group_products(id)
  team_id = team_id.to_i
  halt 403 unless @my_teams.include?(team_id) && @assessment.moment_to_evaluate?

  external_url = params['external_url'].to_s.strip
  upload = params['product_file']
  has_file = upload.is_a?(Hash) && !upload[:tempfile].nil?
  values = {}
  if has_file
    filename = upload[:filename].to_s.split(/[\\\/]/).last.to_s.scrub.gsub(/[[:cntrl:]]/, '')[0, 255]
    size = upload[:tempfile].size
    halt 422, 'El archivo debe tener un nombre y un tamaño entre 1 byte y 25 MiB.' if
      filename.empty? || !size.between?(1, Coeval::GroupProducts::MAX_UPLOAD_BYTES)
    values.merge!(filename: filename, file_data: Sequel.blob(upload[:tempfile].read))
  end
  unless external_url.empty?
    halt 422, 'Ingrese un enlace HTTP o HTTPS válido.' unless
      external_url.bytesize <= 2048 && Coeval::GroupProducts.valid_url?(external_url)
  end

  lock_group_product_assessment do
    halt 403 unless @my_teams.include?(team_id) && @assessment.moment_to_evaluate?
    halt 409, 'El producto ya recibió una evaluación.' unless @group_products.reviews.where(team_id: team_id).empty?

    accepts_files = @group_products.accepts_files?
    accepts_links = @group_products.accepts_links?
    if (has_file && !accepts_files) || (!external_url.empty? && !accepts_links)
      halt 422, t(:Group_product_delivery_invalid)
    end

    dataset = @group_products.products.where(team_id: team_id)
    previous = dataset.select(:filename, :external_url).first || {}
    if !accepts_files || (!has_file && params['remove_product_file'] == '1')
      values.merge!(filename: nil, file_data: nil)
    end

    if !accepts_links || params.key?('external_url')
      values[:external_url] = accepts_links && !external_url.empty? ? external_url : nil
    end

    final = previous.merge(values)
    halt 422, t(:Group_product_delivery_required) unless final[:filename] || final[:external_url]
    write_group_product!(dataset, values.merge(submitted_at: Time.now), team_id)
  end
  add_message(t(:Group_product_saved), :success)
  redirect url('/'), 303
end

get '/assessment/:id/products/:team_id/file' do |id, team_id|
  load_group_products(id)
  team_id = team_id.to_i
  halt 403 unless @product_manager || (@my_teams | @review_targets).include?(team_id)
  product = @group_products.products.where(team_id: team_id).first
  halt 404 unless product && product[:file_data]

  headers 'Cache-Control' => 'private, no-store', 'X-Content-Type-Options' => 'nosniff'
  content_type 'application/octet-stream'
  filename = product[:filename].gsub(/[^a-zA-Z0-9._-]/, '_')
  encoded_filename = URI.encode_www_form_component(product[:filename]).gsub('+', '%20')
  headers 'Content-Disposition' => "attachment; filename=\"#{filename}\"; filename*=UTF-8''#{encoded_filename}"
  product[:file_data]
end

get '/assessment/:id/products/:team_id/review' do |id, team_id|
  load_group_products(id)
  @review_team_id = team_id.to_i
  halt 403 unless @review_targets.include?(@review_team_id)
  @review_from_dashboard = params['from'] == 'dashboard' || !@staff_teams.include?(@review_team_id)
  @product_window = @assessment.moment_to_evaluate? && @assessment[:active] && @product_course[:active]
  halt 403 unless @product_window

  @product_teams = @group_products.teams
  @products = @group_products.product_metadata
  if @peer_targets.include?(@review_team_id) && !@group_products.all_products_submitted?(@products.keys)
    halt 409, t(:Group_product_waiting_for_submissions)
  end
  halt 404 unless @products.key?(@review_team_id)
  load_product_rubric
  @waiting_peer_targets = []
  @my_reviews = @group_products.reviews.where(team_id: @review_team_id, reviewer_id: @product_user.id).to_hash(:team_id)
  @responses_by_review = @group_products.response_values(@my_reviews.values.map { |review| review[:id] })
  haml :'group_products/review', escape_html: true, layout_options: {escape_html: false}
end

post '/assessment/:id/products/:team_id/review' do |id, team_id|
  validate_group_product_token!
  load_group_products(id)
  team_id = team_id.to_i
  halt 403 unless @review_targets.include?(team_id) && @assessment.moment_to_evaluate?
  lock_group_product_assessment do
    halt 403 unless @review_targets.include?(team_id) && @assessment.moment_to_evaluate?
    if @peer_targets.include?(team_id)
      halt 409, t(:Group_product_waiting_for_submissions) unless @group_products.all_products_submitted?
      source_team_id = @my_teams.include?(team_id) ? team_id : @my_teams.first
    end
    halt 404 if @group_products.products.where(team_id: team_id).empty?
    answers = product_review_answers(@assessment.criteria_structure, params['responses'])
    @group_products.save_review(team_id: team_id, reviewer_id: @product_user[:id],
      source_team_id: source_team_id, staff_review: @staff_teams.include?(team_id), answers: answers)
  end
  assigned_review_from_dashboard = params['return_to_dashboard'] == '1' &&
    (@staff_teams | @external_teams).include?(team_id)
  if @peer_targets.include?(team_id) || assigned_review_from_dashboard
    redirect url('/'), 303
  end
  if params['return_to_assessment'] == '1' && @staff_teams.include?(team_id)
    redirect url("/assessment/#{@assessment.id}"), 303
  end
  task = params['task']
  redirect url(%w[self_evaluation review].include?(task) ? "#{@product_base}?task=#{task}" : @product_base)
end

post '/assessment/:id/products/assignments' do |id|
  validate_group_product_token!
  load_group_products(id)
  halt 403 unless @product_manager

  lock_group_product_assessment do
    invitations = $db[:external_evaluator_invitations].where(course_id: @product_course[:id]).exclude(user_id: nil)
    invitation = invitations[id: params['invitation_id'].to_i]
    halt 404 unless invitation

    team_ids = Array(params['team_ids']).map(&:to_i).uniq
    halt 422 unless (team_ids - @group_products.teams.keys).empty?

    assignments = $db[:external_product_assignments].where(
      invitation_id: invitation[:id], team_id: @group_products.teams.keys
    )
    existing = assignments.select_map(:team_id)
    assignments.where(team_id: existing - team_ids).delete
    (team_ids - existing).each { |team_id| assignments.insert(invitation_id: invitation[:id], team_id: team_id) }
  end
  redirect url(params['return_to_assignments'] == '1' ? "#{@product_base}?task=assignments" : @product_base)
end

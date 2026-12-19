require_relative '../spec_helper'
require 'nokogiri'
require 'tempfile'

RSpec.describe 'Group product assessments' do
  before do
    @scenario = create_course_scenario
    @course = @scenario.fetch(:course)
    @assessment = @scenario.fetch(:assessment)
    @assessment.update(product_assessment: true)
    Criterion['criterion_1'].update(criterion_type: 'ordered_levels')
    Criterion.create(id: 'feedback', name: 'Feedback', criterion_type: 'open_ended')
    AssessmentCriterion.create(assessment_id: @assessment.id, criterion_id: 'feedback', criterion_order: 2)
    @source_team = @scenario.fetch(:team)
    @target_team = Team.create(name: 'Team B', assessment_id: @assessment.id, teacher_id: @course[:teacher_id])
    @target_student = create_user(login: 'target', role_id: 'student')
    StudentCourse.create(course_id: @course.id, student_id: @target_student.id)
    StudentTeam.create(team_id: @target_team.id, student_id: @target_student.id)
    @base = "/assessment/#{@assessment.id}/products"
  end

  def token_from_page(path = @base)
    get path
    expect(last_response).to be_ok
    field = Nokogiri::HTML(last_response.body).at_css('input[name="_csrf"]')
    expect(field).not_to be_nil
    field['value']
  end

  def submit_link(team, token)
    post "#{@base}/#{team.id}/submit", title: 'Trabajo grupal', _csrf: token, external_url: 'https://example.test/video'
    expect(last_response).to be_redirect
  end

  def review(team, token, points: '5')
    post "#{@base}/#{team.id}/review", _csrf: token,
      responses: { criterion_1: points, feedback: 'A useful product' }
  end

  it 'saves separate deadlines, validates feedback and restores a common deadline' do
    login_as(@scenario[:teacher])
    path = "/assessment/#{@assessment.id}/edit"
    get path
    page = Nokogiri::HTML(last_response.body)
    expect(page.at_css('#separate_product_deadlines')['checked']).to be_nil
    expect(page.at_css('#end_time_staff_evaluation').ancestors('.form-group').first['hidden']).to be_truthy
    values = { name: @assessment.name, grade_system: 'chilean', active: 'on',
      start_time_evaluation: '2030-01-01T10:00', end_time_evaluation: '2030-01-02T10:00',
      end_time_staff_evaluation: '2030-01-03T10:00', start_time_feedback: '2030-01-03T10:00' }
    post path, values.merge(separate_product_deadlines: '1')
    expect(@assessment.refresh.separate_product_deadlines?).to be(true)
    expect(@assessment[:end_time_staff_evaluation] - @assessment[:end_time_evaluation]).to eq(86400)
    get path
    expect(Nokogiri::HTML(last_response.body).at_css('#end_time_staff_evaluation')['value']).to eq('2030-01-03T10:00')
    post path, values.merge(separate_product_deadlines: '1', end_time_staff_evaluation: '2030-01-04T10:00'),
      'HTTP_REFERER' => path
    expect(last_response).to be_redirect
    expect(@assessment.refresh[:start_time_feedback]).to eq(@assessment[:end_time_staff_evaluation] + 60)
    post path, values.merge(separate_product_deadlines: '1', end_time_staff_evaluation: '2030-01-01T14:00',
                            start_time_feedback: '')
    expect(@assessment.refresh[:start_time_feedback]).to eq(@assessment[:end_time_evaluation] + 60)
    post path, values.merge(separate_product_deadlines: '1', start_time_feedback: '2030-01-03T12:00')
    expect(@assessment.refresh[:start_time_feedback]).to eq(@assessment[:end_time_staff_evaluation] + 7200)
    post path, values
    expect(@assessment.refresh.separate_product_deadlines?).to be(false)
    expect(@assessment[:end_time_staff_evaluation]).to be_nil
  end

  it 'enforces both deadlines for students, teachers and external reviewers' do
    outside = create_user(login: 'outside', role_id: 'external_evaluator')
    invitation = $db[:external_evaluator_invitations].insert(
      course_id: @course.id, user_id: outside.id, name: outside.name, email: outside[:email], accepted_at: Time.now
    )
    $db[:external_product_assignments].insert(invitation_id: invitation, team_id: @target_team.id)
    [@source_team, @target_team].each do |team|
      $db[:group_products].insert(team_id: team.id, external_url: 'https://example.test/video', submitted_at: Time.now)
    end
    now = Time.now
    [@scenario[:student], @scenario[:teacher], outside].each do |user|
      @assessment.update(separate_product_deadlines: true, start_time_evaluation: now - 3600,
        end_time_evaluation: now + 600, end_time_staff_evaluation: now + 600)
      login_as(user)
      token = token_from_page("#{@base}/#{@target_team.id}/review")
      student = user == @scenario[:student]
      @assessment.update(student ? {end_time_evaluation: now - 60} : {end_time_staff_evaluation: now - 60})
      review(@target_team, token)
      expect(last_response.status).to eq(403)
      @assessment.update(end_time_evaluation: student ? now + 600 : now - 60,
        end_time_staff_evaluation: student ? now - 60 : now + 600)
      review(@target_team, token)
      expect(last_response).to be_redirect
    end
  end

  def evaluator_progress_rows
    Nokogiri::HTML(last_response.body).css('#product-evaluator-progress tbody tr').map do |row|
      row.css('th, td').map(&:text)
    end
  end

  it 'summarizes submissions and progress against required reviews for each role' do
    teacher = @scenario.fetch(:teacher)
    outside = create_user(login: 'outside', role_id: 'external_evaluator')
    invitation_id = $db[:external_evaluator_invitations].insert(
      course_id: @course.id, user_id: outside.id, name: outside.name, email: outside[:email], accepted_at: Time.now
    )
    [@source_team, @target_team].each do |team|
      $db[:external_product_assignments].insert(invitation_id: invitation_id, team_id: team.id)
      $db[:group_products].insert(team_id: team.id, external_url: 'https://example.test/video', submitted_at: Time.now)
    end
    products = Coeval::GroupProducts.new(@assessment)
    answers = { 'criterion_1' => '5', 'feedback' => 'Good work' }
    products.save_review(team_id: @target_team.id, reviewer_id: @scenario[:student].id,
      source_team_id: @source_team.id, staff_review: false, answers: answers)
    products.save_review(team_id: @target_team.id, reviewer_id: teacher.id,
      source_team_id: nil, staff_review: true, answers: answers)
    products.save_review(team_id: @target_team.id, reviewer_id: outside.id,
      source_team_id: nil, staff_review: false, answers: answers)

    login_as(teacher)
    get "/assessment/#{@assessment.id}"
    expect(last_response).to be_ok
    page = Nokogiri::HTML(last_response.body)
    summary = page.at_css('#product-progress-summary')
    expect(summary.css('.product-progress-count').map(&:text)).to eq(['2 of 2', '1 of 3', '1 of 2', '1 of 2'])
    expect(summary.next_element.at_css('a')['href']).to eq(@base)

    delivery, students, teachers, external = summary.css('dd').map { |row| row.css('button') }
    expect(delivery.map { |button| button['class'] }).to all(include('btn-success'))
    expect(students.first['class']).to include('btn-warning')
    expect(students.first.text.strip).to eq('50.0%')
    expect(students.last['class']).to include('btn-danger')
    expect(teachers.first.text.strip).to eq('50.0%')
    expect(external.first.text.strip).to eq('50.0%')

    [*delivery, *students, *teachers, *external].each do |button|
      expect(button['data-toggle']).to eq('modal')
      expect(page.at_css(button['data-target'])['role']).to eq('dialog')
    end
    student_modal = page.at_css(students.first['data-target'])
    expect(student_modal.at_css('.modal-title').text).to eq(@source_team.name)
    expect(student_modal.css('tbody th, tbody td').map(&:text)).to eq([@target_team.name, '1 of 2'])
    external_modal = page.at_css(external.first['data-target'])
    expect(external_modal.at_css('.modal-title').text).to eq(outside.name)
    expect(external_modal.css('tbody td').map(&:text)).to contain_exactly('0 of 1', '1 of 1')
  end

  it 'opens the student product workflow directly from the assessment URL' do
    login_as(@scenario.fetch(:student))
    get "/assessment/#{@assessment.id}"

    expect(last_response).to be_ok
    page = Nokogiri::HTML(last_response.body)
    expect(page.at_css("form[action='#{@base}/#{@source_team.id}/submit']")).not_to be_nil
    expect(page.at_css('#assessment-teams, #staff-product-reviews')).to be_nil
  end

  it 'creates a product assessment with the configured minimum and self-evaluation' do
    login_as(@scenario.fetch(:teacher))
    get "/course/#{@course.id}/assessment/new"
    expect(last_response).to be_ok
    expect(last_response.body).to include('Group product assessment')
    post "/course/#{@course.id}/assessments", name: 'New product assessment', active: 'on',
      assessment_type: 'product', product_voter_count: '2', product_self_evaluation: '1',
      criterion: { feedback: '1', criterion_1: '2' },
      product_weights: { student: '60', teacher: '25.5', external: '14.5' }
    expect(last_response).to be_redirect
    created = Assessment[name: 'New product assessment']
    expect(created[:start_time_feedback]).to eq(created[:end_time_evaluation] + 60)
    expect(created.values).to include(product_assessment: true, product_voter_count: 2, product_self_evaluation: true)
    expect(created.criteria_hash).to eq('feedback' => 1, 'criterion_1' => 2)
    expect(Coeval::GroupProducts.weights(created)).to eq(student: 60, teacher: 25.5, external: 14.5)
    follow_redirect!
    page = Nokogiri::HTML(last_response.body)

    get "/assessment/#{created.id}/edit"
    edit_form = Nokogiri::HTML(last_response.body)
    expect(edit_form.css('input[name^="product_weights"]').map { |field| field['value'].to_f })
      .to eq([60.0, 25.5, 14.5])
  end

  it 'explains why no criteria can be selected when the catalog is empty' do
    AssessmentCriterion.where(assessment_id: @assessment.id).delete
    CriterionLevel.dataset.delete
    AssessmentResponse.dataset.delete
    Criterion.dataset.delete
    login_as(@scenario.fetch(:teacher))

    get "/assessment/#{@assessment.id}/edit"
    expect(last_response).to be_ok
    picker = Nokogiri::HTML(last_response.body).at_css('[data-assessment-criteria]')
    expect(picker.text).to include('The criteria catalog is empty.')
    expect(picker.css('[data-criterion-toggle]')).to be_empty
  end

  it 'lets the teacher change the criteria of a saved product assessment before the first review' do
    Criterion.create(id: 'replacement', name: 'Replacement', criterion_type: 'open_ended')
    login_as(@scenario.fetch(:teacher))
    path = "/assessment/#{@assessment.id}/edit"

    get path
    expect(last_response).to be_ok
    picker = Nokogiri::HTML(last_response.body).at_css('[data-assessment-criteria]')
    expect(picker.at_css('details')).to be_nil
    expect(picker.css('[data-criterion-toggle][checked]:not([disabled])').size).to eq(2)

    post path, name: @assessment.name, grade_system: 'chilean', active: 'on',
      replace_criteria: '1', criterion: { feedback: '1', replacement: '2' }
    expect(last_response).to be_ok
    expect(@assessment.criteria_hash).to eq('feedback' => 1, 'replacement' => 2)
  end

  it 'locks the students of both teams after a product vote is sent and received' do
    login_as(@target_student)
    submit_link(@target_team, token_from_page)
    login_as(@scenario[:student])
    submit_link(@source_team, token_from_page)
    review(@target_team, token_from_page)
    expect(last_response).to be_redirect

    login_as(@scenario[:teacher])
    path = "/assessment/#{@assessment.id}"
    free_team = Team.create(name: 'Team C', assessment_id: @assessment.id, teacher_id: @course[:teacher_id])
    unassigned = create_user(login: 'unassigned', role_id: 'student')
    StudentCourse.create(course_id: @course.id, student_id: unassigned.id)

    get path
    form = Nokogiri::HTML(last_response.body).at_css("form[action='#{path}/student_teams']")
    locked = form.css('input[type="checkbox"][checked][disabled]').map { |input| input['value'].to_i }
    expect(locked).to match_array([@scenario[:student].id, @scenario[:peer].id, @target_student.id])
    expect(form.css('select[name="team_id"] option').map { |option| option['value'].to_i }).to eq([free_team.id])

    post "#{path}/student_teams", team_id: free_team.id, student_ids: [@scenario[:student].id, unassigned.id]
    expect(last_response.status).to eq(409)
    expect(StudentTeam.where(team_id: free_team.id)).to be_empty
    expect(StudentTeam[team_id: @source_team.id, student_id: @scenario[:student].id]).not_to be_nil

    removal_path = "#{path}/teams/#{@source_team.id}/students/#{@scenario[:student].id}/remove"
    get path
    page = Nokogiri::HTML(last_response.body)
    expect(page.at_css("button[data-remove-student-action='#{removal_path}']")).to be_nil
    detail = "/team/#{@source_team.id}/student/#{@scenario[:student].id}"
    expect(page.at_css("a[href$='#{detail}?return_to=assessment']")).not_to be_nil
    token = token_from_page("#{detail}/remove")
    post removal_path, _csrf: token
    expect(last_response.status).to eq(409)

    post "#{path}/student_teams", team_id: @target_team.id, student_ids: [unassigned.id]
    expect(last_response.status).to eq(409)
  end

  it 'shows individual votes and shared feedback, then removes only the student’s product votes' do
    student = @scenario[:student]
    [@source_team, @target_team].each do |team|
      $db[:group_products].insert(team_id: team.id, external_url: 'https://example.test/video', submitted_at: Time.now)
    end
    products = Coeval::GroupProducts.new(@assessment)
    [
      [@target_team.id, student.id, @source_team.id, 'Outgoing comment'],
      [@source_team.id, student.id, @source_team.id, 'Self-review comment'],
      [@source_team.id, @target_student.id, @target_team.id, 'Incoming comment'],
      [@target_team.id, @scenario[:peer].id, @source_team.id, 'Teammate comment']
    ].each do |team_id, reviewer_id, source_team_id, comment|
      products.save_review(team_id: team_id, reviewer_id: reviewer_id, source_team_id: source_team_id,
        staff_review: false, answers: { 'criterion_1' => '5', 'feedback' => comment })
    end

    login_as(@scenario[:teacher])
    team_path = "/team/#{@source_team.id}"
    detail_path = "#{team_path}/student/#{student.id}"
    get team_path
    expect(last_response).to be_ok
    expect(Nokogiri::HTML(last_response.body).at_css("tbody a[href$='#{detail_path}']").text).to eq(student.name)

    get detail_path
    expect(last_response).to be_ok
    tables = Nokogiri::HTML(last_response.body).css('section table')
    expect(tables.map { |table| table.css('thead th').map(&:text) }).to eq(
      [%w[Team Collaboration Feedback], ['Evaluator type', 'Evaluator', 'Collaboration', 'Feedback']]
    )
    expect(tables[0].css('tbody tr').map { |row| row.css('td').map(&:text) })
      .to eq([['5', 'Outgoing comment'], ['5', 'Self-review comment']])
    expect(tables[1].css('tbody tr').map { |row| row.css('th, td').map { |cell| cell.text.strip } })
      .to eq([
        ['Self-evaluation', student.name, '5', 'Self-review comment'],
        ['Between teams (Team B)', @target_student.name, '5', 'Incoming comment']
      ])
    expect(tables[1].css('.label')).to be_empty
    expect(last_response.body).not_to include('Teammate comment')

    path = "#{detail_path}/remove"
    token = token_from_page(path)
    expect(last_response.body).to include('permanently deleted', 'belong to the team')
    expect(products.reviews.count).to eq(4)

    post path, _csrf: token, return_to: 'team'
    expect(last_response.status).to eq(303)
    expect(last_response.location).to end_with(team_path)
    expect(StudentTeam[team_id: @source_team.id, student_id: student.id]).to be_nil
    expect(StudentCourse[course_id: @course.id, student_id: student.id]).not_to be_nil
    expect(products.reviews.select_map(:reviewer_id)).to match_array([@target_student.id, @scenario[:peer].id])
    expect(GroupProductResponse.where(criterion_id: 'feedback').select_map(:response_value))
      .to match_array(['Incoming comment', 'Teammate comment'])
    expect(products.products.count).to eq(2)
  end

  it 'counts completed targets only once all required members have reviewed the submitted product' do
    login_as(@target_student)
    token = token_from_page
    submit_link(@target_team, token)
    review(@target_team, token)
    expect(last_response.status).to eq(403)

    login_as(@scenario.fetch(:student))
    token = token_from_page
    expect(last_response.body).to include('Voting opens once every group has submitted its product.')
    review_path = "#{@base}/#{@target_team.id}/review"
    expect(Nokogiri::HTML(last_response.body).at_css("form[action='#{review_path}']")).to be_nil
    review(@target_team, token)
    expect(last_response.status).to eq(409)
    expect($db[:group_product_reviews]).to be_empty

    submit_link(@source_team, token)
    token = token_from_page
    form = Nokogiri::HTML(last_response.body).at_css("form[action='#{review_path}']")
    expect(form.css('legend, label[for]').map(&:text)).to eq(%w[Collaboration Feedback])
    expect(form.css('input[type="radio"][required]').map { |option| option['value'] }).to eq(%w[5 1])
    review(@target_team, token, points: '4')
    expect(last_response.status).to eq(422)
    expect(GroupProductResponse.count).to eq(0)
    review(@target_team, token)
    expect(last_response).to be_redirect
    expect(GroupProductResponse.to_hash(:criterion_id, :response_value))
      .to eq('criterion_1' => '5', 'feedback' => 'A useful product')
    expect(ExternalProductResponse.count).to eq(0)
    review(@target_team, token)
    expect(last_response).to be_redirect
    expect(Coeval::GroupProducts.new(@assessment).pending_by_team).to eq(@source_team.id => 1, @target_team.id => 1)

    login_as(@scenario.fetch(:teacher))
    get @base
    expect(evaluator_progress_rows).to include([@source_team[:name], 'Grupo', '0 de 2', '1', '0.0 %'])

    login_as(@scenario.fetch(:peer))
    review(@target_team, token_from_page)
    expect(last_response).to be_redirect
    expect(Coeval::GroupProducts.new(@assessment).pending_by_team).to eq(@source_team.id => 0, @target_team.id => 1)

    login_as(@scenario.fetch(:teacher))
    token_from_page
    expect(last_response.body).to include('2 de 2 grupos entregaron su producto (100.0 %).')
    expect(evaluator_progress_rows).to include(
      [@source_team[:name], 'Grupo', '1 de 2', '1', '50.0 %'],
      [@target_team[:name], 'Grupo', '0 de 2', '1', '0.0 %']
    )

    login_as(@target_student)
    get "#{@base}?edit_team=#{@target_team.id}"
    expect(Nokogiri::HTML(last_response.body).at_css("#product-form-#{@target_team.id}")).to be_nil
    post "#{@base}/#{@target_team.id}/submit", title: 'Trabajo grupal', _csrf: token_from_page, external_url: 'https://example.test/changed'
    expect(last_response.status).to eq(409)
    expect($db[:group_products][team_id: @target_team.id][:external_url]).to eq('https://example.test/video')
  end

  it 'requires a title without limiting its length' do
    login_as(@target_student)
    token = token_from_page
    field = Nokogiri::HTML(last_response.body).at_css('input[type=text][name=title][required]')
    expect(field['maxlength']).to be_nil
    path = "#{@base}/#{@target_team.id}/submit"
    post path, _csrf: token, title: '   ', external_url: 'https://example.test'
    expect(last_response.status).to eq(422)
    title = 'Á & B ' * 60 + 'fin'
    post path, _csrf: token, title: title, external_url: 'https://example.test'
    expect(last_response).to be_redirect
    get "#{@base}?task=delivery"
    expect(Nokogiri::HTML(last_response.body).at_css('input[name=title]')['value']).to eq(title)
  end

  it 'confirms a submitted link on the dashboard and lets the team edit it on return' do
    @target_student.update(language: 'es')
    login_as(@target_student)
    team_id = @target_team.id
    original_link = 'https://example.test/video?a=1&b=2'
    post "#{@base}/#{team_id}/submit", title: 'Trabajo grupal', _csrf: token_from_page, external_url: original_link
    expect(last_response.status).to eq(303)
    expect(URI.parse(last_response['Location']).path).to eq('/')
    follow_redirect!

    dashboard = Nokogiri::HTML(last_response.body)
    expect(dashboard.at_css('.alert-success').text).to include('El producto se guardó correctamente.')
    submitted = dashboard.at_css('.panel-body .alert-success')
    expect(submitted.at_css('strong').text).to eq('Producto entregado')
    expect(submitted.at_css('a[target="_blank"]').text).to eq(original_link)
    expect(submitted.at_css('a[target="_blank"]')['href']).to eq(original_link)
    delivery = dashboard.at_css("a[href='#{@base}?task=delivery']")
    expect(delivery['class']).to include('btn-success')
    edit_token = token_from_page(delivery['href'])
    product_page = Nokogiri::HTML(last_response.body)
    expect(product_page.at_css("#url-#{team_id}")['value']).to eq(original_link)
    submitted = product_page.at_css("#saved-product-#{team_id}")
    expect(submitted.at_css('strong').text).to eq('Producto entregado')
    link = submitted.at_css('a[target="_blank"]')
    expect(link['href']).to eq(original_link)
    expect(link.text).to eq(original_link)
    expect(product_page.at_css('#review-products')).to be_nil

    updated_link = 'https://example.test/updated'
    post "#{@base}/#{team_id}/submit", title: 'Trabajo grupal', _csrf: edit_token, external_url: updated_link
    expect(last_response.status).to eq(303)
    get @base
    expect(Nokogiri::HTML(last_response.body).at_css("#saved-product-#{team_id} a[target='_blank']").text).to eq(updated_link)
  end

  it 'accepts, displays and lets groups update a product with both delivery formats' do
    login_as(@target_student)
    token = token_from_page
    team_id = @target_team.id
    path = "#{@base}/#{team_id}/submit"
    link = 'https://example.test/supplement'
    Tempfile.create(['video', '.mp4']) do |file|
      file.write('sample file')
      file.flush
      upload = Rack::Test::UploadedFile.new(file.path, 'video/mp4', true)
      post path, title: 'Trabajo grupal', _csrf: token, product_file: upload, external_url: link
    end
    expect(last_response.status).to eq(303)

    get @base
    saved = Nokogiri::HTML(last_response.body).at_css("#saved-product-#{team_id}")
    expect(saved.css('a').map { |link_tag| link_tag['href'] }).to include(link, "#{@base}/#{team_id}/file")

    post path, title: 'Trabajo grupal', _csrf: token, external_url: 'https://example.test/updated'
    expect(last_response.status).to eq(303)
    expect($db[:group_products][team_id: team_id][:file_data]).to eq('sample file')

    post path, title: 'Trabajo grupal', _csrf: token, remove_product_file: '1'
    expect(last_response.status).to eq(303)
    expect($db[:group_products][team_id: team_id]).to include(filename: nil, external_url: 'https://example.test/updated')

    post path, title: 'Trabajo grupal', _csrf: token, external_url: ''
    expect(last_response.status).to eq(422)
    expect($db[:group_products][team_id: team_id][:external_url]).to eq('https://example.test/updated')

    with_session(:teacher_review) do
      login_as(@scenario.fetch(:teacher))
      review(@target_team, token_from_page)
      expect(last_response).to be_redirect
    end

    get "#{@base}?edit_team=#{team_id}"
    expect(Nokogiri::HTML(last_response.body).at_css("#product-form-#{team_id}")).to be_nil
    post path, title: 'Trabajo grupal', _csrf: token, external_url: 'https://example.test/after-review'
    expect(last_response.status).to eq(409)
    expect($db[:group_products][team_id: team_id][:external_url]).to eq('https://example.test/updated')
  end

  it 'limits submission controls and rejects a format disabled in the assessment' do
    login_as(@scenario.fetch(:teacher))
    post "#{@base}/settings", _csrf: token_from_page, product_delivery_mode: 'file'
    expect(last_response).to be_redirect

    login_as(@target_student)
    token = token_from_page
    form = Nokogiri::HTML(last_response.body).at_css("#product-form-#{@target_team.id}")
    expect(form.at_css('[name="product_file"]')).not_to be_nil
    expect(form.at_css('[name="external_url"]')).to be_nil
    post "#{@base}/#{@target_team.id}/submit", title: 'Trabajo grupal', _csrf: token, external_url: 'https://example.test/video'
    expect(last_response.status).to eq(422)

    login_as(@scenario.fetch(:teacher))
    post "/assessment/#{@assessment.id}/edit", name: @assessment.name, grade_system: 'chilean',
      grade_parameter_1: '60', grade_parameter_2: '', active: 'on', product_delivery_mode: 'link'
    expect(last_response.status).to eq(200)
    expect(@assessment.refresh[:product_delivery_mode]).to eq('link')

    login_as(@target_student)
    token = token_from_page
    form = Nokogiri::HTML(last_response.body).at_css("#product-form-#{@target_team.id}")
    expect(form.at_css('[name="product_file"]')).to be_nil
    expect(form.at_css('[name="external_url"]')).not_to be_nil
    submit_link(@target_team, token)
  end

  it 'supports multipart products and prevents changing a product after the first review' do
    @assessment.update(product_voter_count: 1, product_self_evaluation: true)
    login_as(@target_student)
    token = token_from_page
    Tempfile.create(['video', '.mp4']) do |file|
      file.write('simulated video')
      file.flush
      upload = Rack::Test::UploadedFile.new(file.path, 'video/mp4', true)
      post "#{@base}/#{@target_team.id}/submit", title: 'Trabajo grupal', _csrf: token, product_file: upload
    end
    expect(last_response).to be_redirect
    follow_redirect!
    dashboard_submission = Nokogiri::HTML(last_response.body).at_css('.panel-body .alert-success')
    dashboard_download = dashboard_submission.at_css('a[target="_blank"]')
    expect(dashboard_download['href']).to eq("#{@base}/#{@target_team.id}/file")
    get "#{@base}?task=delivery"
    submitted = Nokogiri::HTML(last_response.body).at_css("#saved-product-#{@target_team.id}")
    expect(submitted.at_css('strong').text).to eq('Product submitted')
    download = submitted.at_css('a[target="_blank"]')
    expect(download['href']).to eq("#{@base}/#{@target_team.id}/file")
    get download['href']
    expect(last_response.body).to eq('simulated video')
    expect(last_response.headers['Content-Disposition']).to start_with('attachment;')

    review(@target_team, token)
    expect(last_response.status).to eq(409)

    login_as(@scenario[:student])
    submit_link(@source_team, token_from_page)
    login_as(@target_student)
    token = token_from_page
    review(@target_team, token)
    expect(last_response).to be_redirect
    get "#{@base}?edit_team=#{@target_team.id}"
    expect(Nokogiri::HTML(last_response.body).at_css("#product-form-#{@target_team.id}")).to be_nil
    post "#{@base}/#{@target_team.id}/submit", title: 'Trabajo grupal', _csrf: token, external_url: 'https://example.test/replaced'
    expect(last_response.status).to eq(409)
  end

  it 'withholds peer videos and downloads until the last team submits' do
    $db[:group_products].insert(team_id: @target_team.id, submitted_at: Time.now,
      external_url: 'https://youtu.be/dQw4w9WgXcQ', filename: 'video.mp4', file_data: Sequel.blob('video'))
    login_as(@scenario[:student])
    download = "#{@base}/#{@target_team.id}/file"
    [@base, "#{@base}?task=review"].each do |path|
      get path
      expect(last_response).to be_ok
      expect(last_response.body).not_to include('dQw4w9WgXcQ')
      expect(last_response.body).not_to include(download)
    end
    get download
    expect(last_response.status).to eq(409)

    submit_link(@source_team, token_from_page)
    get download
    expect(last_response.body).to eq('video')
    get @base
    expect(last_response.body).to include('dQw4w9WgXcQ', download)
  end

  it 'isolates delivery, self-evaluation, and peer reviews and opens both votes after all deliveries' do
    @assessment.update(product_self_evaluation: true)
    login_as(@target_student)
    delivery_path = "#{@base}?task=delivery"
    self_path = "#{@base}?task=self_evaluation"
    peer_path = "#{@base}?task=review"

    token = token_from_page(delivery_path)
    page = Nokogiri::HTML(last_response.body)
    expect(page.css('form[method="post"]').map { |form| form['action'] }).to eq(["#{@base}/#{@target_team.id}/submit"])
    expect(page.css('button[disabled]').map(&:text)).to include('Self-evaluate product', 'Review other groups')
    expect(page.at_css('#review-products, table')).to be_nil

    video_url = 'https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ'
    post "#{@base}/#{@target_team.id}/submit", title: 'Trabajo grupal', _csrf: token, external_url: 'https://youtu.be/dQw4w9WgXcQ'
    expect(last_response.status).to eq(303)
    follow_redirect!
    dashboard = Nokogiri::HTML(last_response.body)
    expect(dashboard.at_css('.panel-body .alert-success iframe')['src']).to eq(video_url)

    get delivery_path
    delivery = Nokogiri::HTML(last_response.body).at_css("#saved-product-#{@target_team.id}")
    expect(delivery.at_css('a[target="_blank"]').parent.next_element.at_css('iframe')['src']).to eq(video_url)
    get self_path
    expect(Nokogiri::HTML(last_response.body).at_css('form[action$="/review"]')).to be_nil
    get "#{@base}/#{@target_team.id}/review?from=dashboard"
    expect(last_response.status).to eq(409)
    review(@target_team, token)
    expect(last_response.status).to eq(409)

    login_as(@scenario[:student])
    submit_link(@source_team, token_from_page)
    login_as(@target_student)
    token_from_page(delivery_path)
    page = Nokogiri::HTML(last_response.body)
    expect(page.at_css("a[href='#{self_path}']")).not_to be_nil
    expect(page.at_css("a[href='#{peer_path}']")).not_to be_nil

    login_as(@scenario[:student])
    get peer_path
    panel = Nokogiri::HTML(last_response.body).at_css('section.product-review')
    expect(panel.element_children.map(&:name)).to eq(%w[h3 h3 div p div form])
    expect(panel.css('form .list-group > .list-group-item').size).to eq(2)
    expect(panel.at_css('iframe')['src']).to eq(video_url)

    login_as(@target_student)
    [@target_team, @source_team].each do |team|
      path = "#{@base}/#{team.id}/review?from=dashboard"
      get path
      expect(last_response).to be_ok
      forms = Nokogiri::HTML(last_response.body).css('form[method="post"]')
      expect(forms.map { |form| form['action'] }).to eq(["#{@base}/#{team.id}/review"])
      token = forms.first.at_css('input[name="_csrf"]')['value']
      post forms.first['action'], _csrf: token, return_to_dashboard: '1',
        responses: { criterion_1: '5', feedback: 'Clear results' }
      expect(last_response.status).to eq(303)
      expect(URI.parse(last_response.location).path).to eq('/')
      follow_redirect!
      dashboard = Nokogiri::HTML(last_response.body)
      expect(dashboard.at_css("a.btn-success[href='#{path}']")).not_to be_nil
      message = dashboard.at_css('.product-review-list').previous_element
      if team == @source_team
        expect(message['class']).to include('alert-success', 'evaluation-concluded')
      else
        expect(message['class'].to_s).not_to include('evaluation-concluded')
      end
    end
  end

  it 'locks completed external reviews while editing multiple evaluator columns' do
    login_as(@scenario.fetch(:teacher))
    first, second = %w[alice bob].map do |login|
      user = create_user(login: login, role_id: 'external_evaluator')
      $db[:external_evaluator_invitations].insert(
        course_id: @course.id, user_id: user.id, name: login, email: user[:email], accepted_at: Time.now
      )
    end
    assignments = $db[:external_product_assignments]
    [@source_team, @target_team].each do |team|
      assignments.insert(invitation_id: first, team_id: team.id)
    end
    path = "#{@base}/assignments"
    token = token_from_page(path)
    $db[:group_products].insert(team_id: @target_team.id, external_url: "https://example.test", submitted_at: Time.now)
    $db[:group_product_reviews].insert(team_id: @target_team.id, staff_review: false,
      reviewer_id: $db[:external_evaluator_invitations][id: first][:user_id], submitted_at: Time.now)

    post path, _csrf: token, assignments: { first.to_s => [''], second.to_s => ['', @target_team.id] }
    expect(last_response.status).to eq(303)
    expect(assignments.select_map([:invitation_id, :team_id])).to contain_exactly(
      [first, @target_team.id], [second, @target_team.id]
    )
    follow_redirect!
    table = Nokogiri::HTML(last_response.body).at_css("form[action='#{path}'] table")
    expect(table.css('thead th').size).to eq(3)
    expect(table.css('tbody tr').size).to eq(2)
    cells = table.css("input[value='#{@target_team.id}'][checked]")
    expect(cells.size).to eq(2)
    expect(cells.first['disabled']).not_to be_nil
    expect(cells.last['disabled']).to be_nil
  end

  it 'invites a new evaluator and restricts their access to assigned groups' do
    login_as(@target_student)
    submit_link(@target_team, token_from_page)

    assignments_path = "#{@base}/assignments"
    get assignments_path
    expect(last_response.status).to eq(403)

    login_as(@scenario.fetch(:teacher))
    invitation_url = "/course/#{@course.id}/external-evaluators"
    token = token_from_page(invitation_url)
    invitation_path = nil
    mailer = instance_double(OutgoingEmail)
    allow(OutgoingEmail).to receive(:new).and_return(mailer)
    expect(mailer).to receive(:send_email) do |email, _subject, message|
      expect(email).to eq('outside@example.test')
      invitation_path = message[%r{/external-evaluator/invitation/[0-9a-f]{64}}]
      true
    end
    post invitation_url, _csrf: token, name: 'Outside evaluator', email: 'outside@example.test'
    expect(last_response).to be_redirect
    clear_cookies
    token = token_from_page(invitation_path)
    password = 'invited-password'
    post invitation_path, _csrf: token, decision: 'accept', password: password, password_confirmation: password
    expect(last_response).to be_redirect
    account = User[email: 'outside@example.test']
    expect(account[:role_id]).to eq('external_evaluator')
    invitation = $db[:external_evaluator_invitations][user_id: account.id]

    login_as(@scenario.fetch(:teacher))
    get @base
    expect(last_response).to be_ok
    expect(Nokogiri::HTML(last_response.body).css("form[action='#{@base}/assignments']")).to be_empty

    assessment_path = "/assessment/#{@assessment.id}"
    get assessment_path
    expect(last_response).to be_ok
    button = Nokogiri::HTML(last_response.body).at_css("a.btn[href='#{assignments_path}']")
    expect(button).not_to be_nil

    get "#{@base}?task=assignments"
    expect(last_response.location).to end_with(assignments_path)

    token = token_from_page(button['href'])
    assignments_page = Nokogiri::HTML(last_response.body)
    expect(assignments_page.at_css("a[href='#{assessment_path}']")).not_to be_nil
    expect(assignments_page.at_css('#product-results')).to be_nil
    post assignments_path, _csrf: token, assignments: { invitation[:id].to_s => [@target_team.id] }
    expect(last_response.status).to eq(303)
    expect(last_response.location).to end_with(assignments_path)
    follow_redirect!
    expect(last_response).to be_ok
    expect(Nokogiri::HTML(last_response.body).at_css("input[value='#{@target_team.id}'][checked]")).not_to be_nil
    post '/login', user: account[:email], password: password
    follow_redirect!
    expect(last_response.body).to include(@base)
    dashboard = Nokogiri::HTML(last_response.body)
    expect(dashboard.at_css("a[href='#{@base}?task=review']")).to be_nil
    rows = dashboard.css('.product-review-list tbody tr')
    expect(rows.map { |row| row.at_css('th').text }).to eq(['Team B'])
    expect(rows.first.text).to include('Por evaluar')
    assigned_review = rows.first.at_css('a')['href']
    expect(assigned_review).to eq("#{@base}/#{@target_team.id}/review?from=dashboard")
    token = token_from_page(assigned_review)
    expect(Nokogiri::HTML(last_response.body).at_css('input[name="return_to_dashboard"]')).not_to be_nil
    expect(last_response.body).to include('Team B')
    expect(last_response.body).not_to include('Team A')
    get "#{@base}/#{@source_team.id}/review"
    expect(last_response.status).to eq(403)
    review(@source_team, token)
    expect(last_response.status).to eq(403)
    post assigned_review, _csrf: token, return_to_dashboard: '1',
      responses: { criterion_1: '5', feedback: 'A useful product' }
    expect(last_response.status).to eq(303)
    expect(URI.parse(last_response.location).path).to eq('/')
    submitted = $db[:group_product_reviews][reviewer_id: account.id]
    expect(submitted[:source_team_id]).to be_nil
    get '/'
    dashboard = Nokogiri::HTML(last_response.body)
    expect(dashboard.at_css('.product-review-list tbody tr').text).to include('Evaluado')
    expect(dashboard.at_css('.product-review-list').previous_element.text).to eq('Evaluación concluida')
    expect(ExternalProductResponse.where(review_id: submitted[:id]).to_hash(:criterion_id, :response_value))
      .to eq('criterion_1' => '5', 'feedback' => 'A useful product')
    expect(GroupProductResponse.count).to eq(0)

    login_as(@scenario.fetch(:teacher))
    get @base
    expect(evaluator_progress_rows).to include(['Outside evaluator', 'Revisor externo', '1 de 2', '1', '50.0 %'])
    get "/assessment/#{@assessment.id}/edit"
    picker = Nokogiri::HTML(last_response.body).at_css('[data-assessment-criteria]')
    expect(picker.css('[data-criterion-toggle][checked][disabled]').size).to eq(2)
    expect(picker.css('[data-criterion-order]:not([disabled])')).to be_empty
    expect(picker.at_css('input[name="replace_criteria"]')).to be_nil

    post "/assessment/#{@assessment.id}/edit", name: 'Updated name', grade_system: 'chilean', active: 'on'
    expect(last_response).to be_ok
    expect(@assessment.refresh.name).to eq('Updated name')

    post "/assessment/#{@assessment.id}/edit", name: @assessment.name, grade_system: 'chilean',
      grade_parameter_1: '60', grade_parameter_2: '', active: 'on', replace_criteria: '1',
      criterion: { feedback: '7' }
    expect(last_response.status).to eq(409)
    expect(@assessment.criteria_hash).to eq('criterion_1' => 1, 'feedback' => 2)
  end
  it 'shows the course teachers their own review status and opens a single group rubric below its product' do
    assistant = @scenario[:assistant]
    AssistantTeacher.create(course_id: @course.id, teacher_id: assistant.id)
    youtube = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=10'
    $db[:group_products].insert(team_id: @target_team.id, external_url: youtube, submitted_at: Time.now)
    @assessment.update(description: 'Instructions for the product')
    overview = "/assessment/#{@assessment.id}"
    review_path = "#{@base}/#{@target_team.id}/review"

    login_as(assistant)
    get "#{overview}/"
    expect(last_response).to be_ok
    expect(last_response.body).to include('Instructions for the product')
    page = Nokogiri::HTML(last_response.body)
    rows = page.css('#staff-product-reviews tbody tr')
    expect(rows.map { |row| row.at_css('th').text }).to eq(['Team A', 'Team B'])
    expect(rows.first.text).to include('Not yet reviewed', 'Awaiting submission')
    expect(rows.last.at_css("a[href='#{review_path}']").text.strip).to eq('Review product')
    expect(page.css("a[href='#{overview}/edit']")).to be_empty

    token = token_from_page(review_path)
    page = Nokogiri::HTML(last_response.body)
    panel = page.at_css('section.product-review')
    expect(panel.element_children.map(&:name)).to eq(%w[div p div form])
    expect(panel.css('form .list-group > .list-group-item').size).to eq(2)
    expect(page.at_css('.breadcrumb li.active').text.strip).to eq('Team B')
    expect(page.at_css('section.product-review .panel-body')).to be_nil
    expect(panel.at_css('form a.btn-default')['href']).to eq(overview)
    expect(panel.at_css('a[target="_blank"]')['href']).to eq(youtube)
    expect(panel.at_css('iframe')['src']).to eq('https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ')
    expect(panel.css('form legend, form label[for]').map(&:text)).to eq(%w[Collaboration Feedback])
    expect(page.css('section.product-review').size).to eq(1)

    post review_path, _csrf: token, return_to_assessment: '1', title: 'Unauthorized',
      responses: { criterion_1: '5', feedback: 'Excellent example' }
    expect(last_response.status).to eq(303)
    follow_redirect!
    expect(Nokogiri::HTML(last_response.body).at_css('#staff-product-reviews tbody tr:last-child').text)
      .to include('Reviewed', 'Edit product review')

    login_as(@scenario[:teacher])
    get overview
    expect(Nokogiri::HTML(last_response.body).at_css('#staff-product-reviews tbody tr:last-child').text)
      .to include('Not yet reviewed', 'Review product')
    get review_path
    expect(last_response).to be_ok
    expect(Nokogiri::HTML(last_response.body).at_css('form textarea').text).to be_empty

    $db[:group_products].where(team_id: @target_team.id).update(
      external_url: 'https://www.youtube.com.example.test/watch?v=dQw4w9WgXcQ',
      filename: 'explanation.pdf', file_data: Sequel.blob('example')
    )
    get review_path
    panel = Nokogiri::HTML(last_response.body).at_css('section.product-review')
    file_link = panel.at_css("a[href='#{@base}/#{@target_team.id}/file'][target='_blank']")
    expect(file_link.text).to eq('explanation.pdf')
    expect(panel.at_css('iframe')).to be_nil

    login_as(@target_student)
    get review_path
    expect(last_response.status).to eq(403)

    login_as(@scenario[:teacher])
    token = token_from_page(review_path)
    expect(Nokogiri::HTML(last_response.body).at_css('form input[type=text][name=title]')).not_to be_nil
    answers = { criterion_1: '5', feedback: 'Good' }
    post review_path, _csrf: token, title: 'Título <original>', responses: answers
    expect(last_response).to be_redirect
    post review_path, _csrf: token, title: 'Replacement', responses: answers
    expect(last_response).to be_redirect
    get review_path
    panel = Nokogiri::HTML(last_response.body).at_css('section.product-review')
    expect(panel.at_css('h3').text).to eq('Título <original>')
    expect(panel.at_css('input[name=title]')).to be_nil
    get overview
    expect(Nokogiri::HTML(last_response.body).at_css('#staff-product-reviews').text).to include('Título <original>')
  end

  it 'lets staff vote within their assignments without counting them as student voters' do
    assigned_teacher = create_user(login: 'assigned_teacher', role_id: 'teacher')
    collaborator = @scenario.fetch(:assistant)
    AssistantTeacher.create(course_id: @course.id, teacher_id: collaborator.id)
    @target_team.update(teacher_id: assigned_teacher.id)
    login_as(@target_student)
    submit_link(@target_team, token_from_page)

    login_as(assigned_teacher)
    expect(last_response.body).to include(@base)
    dashboard = Nokogiri::HTML(last_response.body)
    expect(dashboard.at_css("a[href='#{@base}?task=review']")).to be_nil
    rows = dashboard.css('.product-review-list tbody tr')
    expect(rows.map { |row| row.at_css('th').text }).to eq(['Team B'])
    expect(rows.first.text).to include('Not yet reviewed', 'Trabajo grupal')
    expect(rows.first.at_css('a')['href']).to eq("#{@base}/#{@target_team.id}/review?from=dashboard")
    token = token_from_page
    review(@source_team, token)
    expect(last_response.status).to eq(403)
    review(@target_team, token)
    expect(last_response).to be_redirect

    [@scenario.fetch(:teacher), collaborator].each do |teacher|
      login_as(teacher)
      expect(last_response.body).to include(@base)
      review(@target_team, token_from_page)
      expect(last_response).to be_redirect
    end

    reviews = $db[:group_product_reviews].where(team_id: @target_team.id)
    expect(reviews.count).to eq(3)
    expect(reviews.where(staff_review: true, source_team_id: nil).count).to eq(3)
    expect(GroupProductResponse.count).to eq(6)
    expect(ExternalProductResponse.count).to eq(0)
    expect(Coeval::GroupProducts.new(@assessment).pending_by_team[@source_team.id]).to eq(1)

    login_as(@scenario.fetch(:teacher))
    get @base
    expect(evaluator_progress_rows).to include(
      [@scenario.fetch(:teacher)[:name], 'Docente', '1 de 2', '2', '50.0 %'],
      [collaborator[:name], 'Docente', '1 de 2', '2', '50.0 %'],
      [assigned_teacher[:name], 'Docente', '1 de 2', '1', '50.0 %'],
      [@source_team[:name], 'Grupo', '0 de 2', '1', '0.0 %']
    )
  end

  it 'lets managers preview each role using the configured rubric and example data' do
    @assessment.update(product_self_evaluation: true, product_delivery_mode: 'link')
    levels = @assessment.criteria_structure.first.fetch(:levels)
    expect(levels).not_to be_empty
    login_as(@scenario.fetch(:teacher))
    get "/assessment/#{@assessment.id}"
    buttons = Nokogiri::HTML(last_response.body).css("a[href*='/products/preview/']")
    expect(buttons.map(&:text)).to eq(['Student', 'External reviewer', 'Teacher'])

    %w[student external teacher].each do |role|
      get "#{@base}/preview/#{role}"
      expect(last_response.status).to eq(200)
      page = Nokogiri::HTML(last_response.body)
      expect(page.at_css('a[aria-current="page"]')['href']).to end_with("/preview/#{role}")
      panels = page.css('section.product-review')
      expect(panels.size).to eq(role == 'student' ? 2 : 1)
      panels.each do |panel|
        expect(panel.at_css('a[download]')['href']).to end_with('/examples/producto-de-ejemplo.txt')
        expect(panel.at_css('a[href="https://example.org/"]')).not_to be_nil
        expect(panel.css('fieldset.criterion-options[disabled] input[type="radio"]').map { |radio| radio['value'] })
          .to eq(levels.map { |level| level[:points].to_s })
      end
      expect(page.at_css('fieldset[disabled] textarea[name="responses[feedback]"]')).not_to be_nil
      expect(page.css('form[method="post"]')).to be_empty
      expect(page.css('input[name="external_url"]').any?).to eq(role == 'student')
      expect(last_response.body).to include('Sample product')
      expect(last_response.body).not_to include('Team A', 'Team B')
    end

    get '/examples/producto-de-ejemplo.txt'
    expect(last_response).to be_ok
    expect(last_response.body).to include('Registro del consumo de agua')

    login_as(@scenario.fetch(:student))
    get "#{@base}/preview/external"
    expect(last_response.status).to eq(403)
  end

  it 'shows anonymous averages and separate comment sections by source' do
    $db[:group_products].insert(team_id: @target_team.id, external_url: "https://example.test", submitted_at: Time.now)
    products = Coeval::GroupProducts.new(@assessment)
    external = create_user(login: 'anonymous_external', role_id: 'external_evaluator')
    [
      [@scenario[:student], @source_team.id, false, '5', 'First observation'],
      [@scenario[:peer], @source_team.id, false, '1', 'Second observation'],
      [@scenario[:teacher], nil, true, '5', 'Teaching note'],
      [external, nil, false, '1', 'Outside note']
    ].each do |user, source, staff, points, comment|
      products.save_review(team_id: @target_team.id, reviewer_id: user.id, source_team_id: source,
        staff_review: staff, answers: { 'criterion_1' => points, 'feedback' => comment })
    end

    login_as(@target_student)
    get "#{@base}?task=feedback"
    expect(last_response).to be_ok
    page = Nokogiri::HTML(last_response.body)
    rows = page.at_css('table').css('tbody tr:not(.active)')
    expect(rows.map { |row| row.css('th, td').map { |cell| cell.text.strip } }).to eq([
      ['Peers', '3.00'], ['Teachers', '5.00'], ['External reviewers', '1.00']
    ])
    sections = page.css("section > h4").select { |heading| heading.text.include?("Qualitative feedback") }.map(&:parent)
    expect(sections.map { |section| section.css('td').map(&:text).sort }).to eq([
      ['First observation', 'Second observation'], ['Teaching note'], ['Outside note']
    ])
    expect(page.text).not_to include(external.name)
  end

  it 'previews student product forms and feedback using the real group and its responses' do
    student = @target_student
    path = "/assessment/#{@assessment.id}/student/#{student.id}/preview"
    comment = "Clear results.\nAdd <one> example."
    login_as(student)
    submit_link(@target_team, token_from_page)
    login_as(@scenario[:student])
    submit_link(@source_team, token_from_page)
    post "#{@base}/#{@target_team.id}/review", _csrf: token_from_page,
      responses: { criterion_1: '5', feedback: comment }
    expect(last_response).to be_redirect

    login_as(student)
    get @base
    student_page = Nokogiri::HTML(last_response.body)
    expected_labels = student_page.css('section.product-review form legend, section.product-review form label[for]').map(&:text)
    expect(expected_labels).to eq(%w[Collaboration Feedback])
    expect(student_page.at_css('td[style*="pre-wrap"]').text).to eq(comment)

    get '/'
    feedback_link = Nokogiri::HTML(last_response.body).at_css("a[href='#{@base}?task=feedback']")
    expect(feedback_link).not_to be_nil
    get feedback_link['href']
    feedback_page = Nokogiri::HTML(last_response.body)
    expect(feedback_page.at_css('table').to_html).to eq(student_page.at_css('table').to_html)
    expect(feedback_page.at_css('#submit-product, #review-products')).to be_nil

    login_as(@scenario[:teacher])
    get "/assessment/#{@assessment.id}"
    row = Nokogiri::HTML(last_response.body).at_css("tr:has(a[href='#{path}/survey'])")
    expect(row.at_css("a[href='#{path}/feedback']")).not_to be_nil

    get "#{path}/survey"
    follow_redirect!
    survey = Nokogiri::HTML(last_response.body)
    expect(survey.css('section.product-review form legend, section.product-review form label[for]').map(&:text)).to eq(expected_labels)
    expect(survey.at_css('section.product-review form fieldset[disabled]')).not_to be_nil
    expect(survey.css('form[method="post"]')).to be_empty

    get "#{path}/feedback"
    follow_redirect!
    preview = Nokogiri::HTML(last_response.body)
    expect(preview.at_css('table').to_html).to eq(student_page.at_css('table').to_html)

    get "#{@base}/feedback/preview"
    expect(last_response).to be_ok
    expect(last_response.body).to include('Scores and comments are examples.', 'Add an example')
    expect(last_response.body).not_to include('Clear results.')

    @assessment.update(start_time_feedback: Time.now + 3600)
    get "#{path}/feedback"
    follow_redirect!
    expect(last_response.body).not_to include('Clear results.')

    login_as(student)
    get "#{path}/feedback"
    expect(last_response.status).to eq(403)
  end

  it 'validates and applies the configured weighting to the mean score for each role' do
    login_as(@scenario.fetch(:teacher))
    token = token_from_page
    post "#{@base}/settings", _csrf: token,
      product_weights: { student: '40', teacher: '30', external: '20' }
    expect(last_response.status).to eq(422)
    expect(Coeval::GroupProducts.weights(@assessment.refresh)).to eq(student: 100, teacher: 0, external: 0)

    post "/assessment/#{@assessment.id}/edit", name: @assessment.name, grade_system: 'chilean',
      grade_parameter_1: '60', grade_parameter_2: '', active: 'on',
      product_weights: { student: '50', teacher: '30', external: '20' }
    expect(last_response.status).to eq(200)

    $db[:group_products].insert(team_id: @target_team.id, external_url: 'https://example.test/video', submitted_at: Time.now)
    external = create_user(login: 'external_weight', role_id: 'external_evaluator')
    products = Coeval::GroupProducts.new(@assessment.refresh)
    $db.transaction do
      products.save_review(team_id: @target_team.id, reviewer_id: @scenario[:student].id, source_team_id: @source_team.id,
        staff_review: false, answers: { 'criterion_1' => '5', 'feedback' => 'Student' })
      products.save_review(team_id: @target_team.id, reviewer_id: @scenario[:peer].id, source_team_id: @source_team.id,
        staff_review: false, answers: { 'criterion_1' => '1', 'feedback' => 'Peer' })
      products.save_review(team_id: @target_team.id, reviewer_id: @scenario[:teacher].id, source_team_id: nil,
        staff_review: true, answers: { 'criterion_1' => '5', 'feedback' => 'Teacher' })
    end
    get @base
    expect(Nokogiri::HTML(last_response.body).at_css('tr.active').text).to include('Awaiting votes')

    $db.transaction do
      products.save_review(team_id: @target_team.id, reviewer_id: external.id, source_team_id: nil,
        staff_review: false, answers: { 'criterion_1' => '1', 'feedback' => 'External' })
    end
    get @base
    row = Nokogiri::HTML(last_response.body).at_css('tr.active')
    expect(row.css('td').map { |cell| cell.text.strip }).to eq(['3.20 (3.8)', ''])

    page = Nokogiri::HTML(last_response.body)
    expect(page.at_css('form[action$="/review"]')).to be_nil
    headings = page.css('h2').map { |heading| heading.text.strip }
    expect(headings.first(3)).to eq(['Review progress by group', 'Progress by evaluator', 'Product assessment results'])
    rows = page.css('#product-results-summary tbody tr')
    expect(rows.size).to eq(2)
    expect(rows.first.css('td').map { |cell| cell.text.strip }).to eq(['Awaiting votes'] * 2)
    expect(rows.last.css('td').map { |cell| cell.text.strip }).to eq(['3.20 (3.8)', '55.00% (3.8)'])
    link = rows.last.at_css('th a')
    expect(link.text.strip).to eq(@target_team[:name])
    expect(page.at_css(link['href']).next_element.at_css('tr.active')).not_to be_nil

    expect(rows.first.at_css('button')).to be_nil
    button = rows.last.at_css('th button[data-toggle="modal"]')
    expect(button.at_css('.glyphicon-eye-open')).not_to be_nil
    preview = page.at_css(button['data-target'])
    expect(preview.at_css('.modal-title').text).to include(@target_team[:name])
    expect(preview.at_css('tr.active').text).to include('3.20 (3.8)')
    expect(preview.css('section td').map { |cell| cell.text.strip }).to match_array(%w[Student Peer Teacher External])

    export_path = "/assessment/#{@assessment.id}/export_excel"
    overview_path = "/assessment/#{@assessment.id}"
    expect(page.css("a[href='#{export_path}'], a[href='#{overview_path}/edit']")).to be_empty
    expect(page.css("a[href^='#{@base}/preview/'], a[href='#{@base}/feedback/preview']")).to be_empty
    get overview_path
    overview = Nokogiri::HTML(last_response.body)
    expect(overview.at_css("a[href='#{export_path}']")).not_to be_nil

    get export_path
    expect(last_response).to be_ok
    expect(last_response.headers['Content-Disposition']).to include('resultados_productos_', '.xlsx')

    require 'simple_xlsx_reader'
    Tempfile.create(['product-results', '.xlsx']) do |file|
      file.binmode
      file.write(last_response.body)
      file.flush
      sheet = SimpleXlsxReader.open(file.path).sheets.first
      sheet.rows.slurp
      expect(sheet.headers.last(2)).to eq(['Weighted average', 'Grade total'])
      expect(sheet.data.to_a).to eq([
        [@source_team[:name], nil, nil, nil, nil, nil],
        [@target_team[:name], 50.0, 100.0, 0.0, 55.0, 3.8]
      ])
    end

    login_as(@target_student)
    get export_path
    expect(last_response.status).to eq(403)
  end

  it 'shows a copyable invitation and resends pending invitations' do
    login_as(@scenario.fetch(:teacher))
    path = "/course/#{@course.id}/external-evaluators"
    csrf = token_from_page(path)
    original_token = SecureRandom.hex(32)
    original_link = "/external-evaluator/invitation/#{original_token}"
    id = $db[:external_evaluator_invitations].insert(
      course_id: @course.id, email: 'outside@example.test', name: 'Outside <Reviewer>',
      token_digest: Digest::SHA256.hexdigest(original_token), expires_at: Time.now + 3600, email_sent: true
    )

    get path
    page = Nokogiri::HTML(last_response.body)
    expect(page.at_css("form[action$='/#{id}/resend']")).not_to be_nil
    expect(page.at_css("button[formaction$='/#{id}/message']")).not_to be_nil

    allow(OutgoingEmail).to receive(:new)
    post "#{path}/#{id}/message", _csrf: csrf
    expect(OutgoingEmail).not_to have_received(:new)
    expect(last_response).to be_ok
    expect(last_response.headers['Cache-Control']).to eq('no-store')
    page = Nokogiri::HTML(last_response.body)
    expect(page.at_css('#invitation-subject')['value']).to include(@course[:name])
    body = page.at_css('#invitation-body').text
    expect(body).to include("Hola, Outside <Reviewer>.\n\n")
    link_pattern = %r{/external-evaluator/invitation/[0-9a-f]{64}}
    manual_link = body[link_pattern]
    get original_link
    expect(last_response).to be_ok

    resent_link = nil
    mailer = instance_double(OutgoingEmail)
    allow(OutgoingEmail).to receive(:new).and_return(mailer)
    expect(mailer).to receive(:send_email).ordered.and_return(false)
    expect(mailer).to receive(:send_email).ordered do |email, subject, message|
      expect(email).to eq('outside@example.test')
      expect(subject).to include(@course[:name])
      resent_link = message[link_pattern]
      true
    end

    post "#{path}/#{id}/resend", _csrf: csrf
    expect(last_response.status).to eq(303)
    get original_link
    expect(last_response).to be_ok

    post "#{path}/#{id}/resend", _csrf: csrf
    expect(last_response.status).to eq(303)
    get resent_link
    expect(last_response).to be_ok

    post manual_link, _csrf: token_from_page(manual_link), decision: 'decline'
    expect(last_response).to be_redirect
    get resent_link
    expect(last_response.status).to eq(404)
    get path
    expect(Nokogiri::HTML(last_response.body).at_css("button[formaction$='/#{id}/message']")).to be_nil
    post "#{path}/#{id}/resend", _csrf: csrf
    expect(last_response.status).to eq(409)
  end

  it 'binds an invitation to the existing account after login and consumes the link' do
    account = @scenario.fetch(:assistant)
    raw_token = SecureRandom.hex(32)
    invitation_id = $db[:external_evaluator_invitations].insert(
      course_id: @course.id, email: account[:email], name: account[:name],
      token_digest: Digest::SHA256.hexdigest(raw_token), expires_at: Time.now + 3600
    )
    invitation_path = "/external-evaluator/invitation/#{raw_token}"

    token = token_from_page(invitation_path)
    post invitation_path, _csrf: token, decision: 'accept'
    expect(last_response.status).to eq(403)
    post '/login', user: account[:login], password: SpecData::PASSWORD
    expect(URI.parse(last_response['Location']).path).to eq(invitation_path)
    token = token_from_page(invitation_path)
    post invitation_path, _csrf: token, decision: 'accept'
    expect(last_response).to be_redirect
    expect($db[:external_evaluator_invitations][id: invitation_id]).to include(user_id: account.id, token_digest: nil)
    expect(account.refresh[:role_id]).to eq('guest')
    get invitation_path
    expect(last_response.status).to eq(404)
  end

end

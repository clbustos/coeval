# encoding: UTF-8

require_relative '../spec_helper'
require 'nokogiri'

RSpec.describe 'Dashboard' do
  describe 'student assessment periods' do
    before do
      @scenario = create_course_scenario
      @student = @scenario.fetch(:student)
      @student.update(language: 'es')
      @now = Time.now
      @hour = 3600
    end

    def add_assessment(name, hours, product: false, assigned: true, active: true)
      dates = %i[start_time_evaluation end_time_evaluation start_time_feedback end_time_feedback]
                .zip(hours.map { |hour| @now + hour * @hour }).to_h
      assessment = Assessment.create(
        **dates, name: name, course_id: @scenario.fetch(:course).id, active: active,
        product_assessment: product, grade_system: 'chilean', grade_parameter_1: 60
      )
      if product && assigned
        team = Team.create(name: name, assessment_id: assessment.id, teacher_id: @scenario.fetch(:teacher).id)
        StudentTeam.create(team_id: team.id, student_id: @student.id)
      end
      assessment
    end

    it 'shows only open information entry or feedback for the student' do
      entry_open = add_assessment('Peer entry open', [-1, 1, 2, 3])
      feedback_open = add_assessment('Product feedback open', [-3, -2, -1, 1], product: true)
      hidden = [
        add_assessment('Peer waiting for feedback', [-3, -2, 2, 3]),
        add_assessment('Product already finished', [-4, -3, -2, -1], product: true),
        add_assessment('Peer scheduled in the future', [1, 2, 3, 4]),
        add_assessment('Product without assignment', [-1, 1, 2, 3], product: true, assigned: false),
        add_assessment('Disabled peer entry', [-1, 1, 2, 3], active: false)
      ]
      login_as(@student)

      expect(last_response.body).to include('Evaluaciones pasadas', '/assessments/past')
      expect(last_response.body).to include(entry_open.name, feedback_open.name)
      hidden.each { |assessment| expect(last_response.body).not_to include(assessment.name) }
    end

    it 'renders product assessments as panels while escaping user-entered text' do
      assessment = add_assessment('Product <em>title</em>', [-1, 1, 2, 3], product: true)
      assessment.update(description: "First line\n<img src=x>", product_self_evaluation: true)
      login_as(@student)

      html = Nokogiri::HTML(last_response.body)
      product_path = "/assessment/#{assessment.id}/products"
      panel = html.css('.panel').find { |node| node.at_css(".panel-footer a[href='#{product_path}?task=delivery']") }
      expect(panel.at_css('.panel-heading .panel-title').text).to include(assessment.name)
      expect(panel.at_css('.panel-body p.help-block').text).to include(assessment.course.timezone)
      expect(panel.at_css('.panel-body').text).to include('First line', '<img src=x>')
      expect(panel.at_css('.panel-body br')).not_to be_nil
      expect(panel.at_css('.panel-body img, .panel-title em')).to be_nil

      get product_path
      product_page = Nokogiri::HTML(last_response.body)
      expect(product_page.at_css('p.help-block').text).to include(assessment.course.timezone)
    end

    it 'shows completion before the peer list only after the student has submitted every review' do
      assessment = @scenario[:assessment]
      login_as(@student)
      page = Nokogiri::HTML(last_response.body)
      banner = page.at_css('.evaluation-concluded.alert-success')
      expect(banner.text).to eq('Evaluación concluida')
      expect(banner.next_element['class']).to eq('list-group')

      StudentAssessment.where(team_id: @scenario[:team].id, student_from: @student.id,
        student_to: @scenario[:peer].id).update(complete: false)
      get "/assessment/#{assessment.id}"
      expect(Nokogiri::HTML(last_response.body).at_css('.evaluation-concluded')).to be_nil
    end

    it 'marks delivery and reviews independently when their respective tasks are complete' do
      assessment = add_assessment('Product tasks', [-1, 1, 2, 3], product: true)
      assessment.update(product_self_evaluation: true, product_voter_count: 1)
      own_team = assessment.teams.first
      teammate = @scenario[:peer]
      teammate.update(language: 'es')
      StudentTeam.create(team_id: own_team.id, student_id: teammate.id)
      other_teams = %w[Other1 Other2].map do |name|
        Team.create(name: name, assessment_id: assessment.id, teacher_id: @scenario.fetch(:teacher).id)
      end
      products = $db[:group_products]
      reviews = $db[:group_product_reviews]
      product = {external_url: 'https://example.test/product', submitted_at: @now}
      review = {reviewer_id: @student.id, source_team_id: own_team.id, submitted_at: @now}
      path = "/assessment/#{assessment.id}/products"
      login_as(@student)
      page = Nokogiri::HTML(last_response.body)
      expect(page.at_css("a[href='#{path}?task=delivery']")['class']).to include('btn-default')
      expect(page.css('.product-review-list button[disabled]').map(&:text)).to eq(['Pendiente de entrega'] * 3)
      expect(page.at_css("a[href='#{path}?task=review'], a[href='#{path}?task=self_evaluation']")).to be_nil

      products.insert(product.merge(team_id: own_team.id))
      products.insert(product.merge(team_id: other_teams.first.id))
      get '/'
      page = Nokogiri::HTML(last_response.body)
      expect(page.at_css("a.btn-success[href='#{path}?task=delivery']")).not_to be_nil
      expect(page.css('.product-review-list a')).to be_empty
      expect(page.css('.product-review-list button[disabled]').map(&:text)).to include('Autoevaluar el producto')

      products.insert(product.merge(team_id: other_teams.last.id))
      reviews.insert(review.merge(team_id: other_teams.first.id))
      get '/'
      page = Nokogiri::HTML(last_response.body)
      links = [own_team, *other_teams].map do |team|
        page.at_css(".product-review-list a[href='#{path}/#{team.id}/review?from=dashboard']")
      end
      expect(links.map { |link| link['class'].split.last }).to eq(%w[btn-warning btn-success btn-warning])
      expect(links.first.text).to eq('Autoevaluar el producto')
      expect(links[1].ancestors('tr').first.at_css('td.text-success').text).to eq('Mínimo de votos logrado')

      login_as(teammate)
      page = Nokogiri::HTML(last_response.body)
      row = page.at_css(".product-review-list a[href='#{path}/#{other_teams.first.id}/review?from=dashboard']").ancestors('tr').first
      expect(row.at_css('td.text-success').text).to eq('Mínimo de votos logrado')
      expect(row.at_css('a.btn-default').text).to eq('Evaluar producto')
      expect(page.at_css('.evaluation-concluded + .product-review-list')).to be_nil

      get path
      document = Nokogiri::HTML(last_response.body)
      expect(document.at_css('#submit-product')).not_to be_nil
      expect(document.at_css('#review-products')).not_to be_nil
    end

    it 'lists the student’s past peer and group assessments after both periods end' do
      past_peer = add_assessment('Previous peer assessment', [-6, -5, -4, -3], active: false)
      past_product = add_assessment('Previous product assessment', [-5, -4, -3, -2], product: true)
      hidden = [
        add_assessment('Awaiting feedback', [-5, -4, 1, 3]),
        add_assessment('Future assessment', [1, 2, 3, 4]),
        add_assessment('Unassigned past product', [-5, -4, -3, -2], product: true, assigned: false)
      ]
      login_as(@student)
      get '/assessments/past'

      expect(last_response).to be_ok
      expect(last_response.body).to include('Evaluaciones pasadas', past_peer.name, past_product.name)
      expect(last_response.body.index(past_product.name)).to be < last_response.body.index(past_peer.name)
      hidden.each { |assessment| expect(last_response.body).not_to include(assessment.name) }

      another_student = create_user(login: 'another_student', role_id: 'student')
      login_as(another_student)
      get '/assessments/past'
      expect(last_response.body).to include('You have no past assessments yet.')
      expect(last_response.body).not_to include(past_peer.name, past_product.name)
    end
  end

  describe 'GET /' do
    it 'shows active courses assigned to the lead teacher' do
      scenario = create_course_scenario
      inactive_course = Course.create(
        name: 'Inactive Course',
        description: 'Should not appear',
        institution_id: default_institution_id,
        teacher_id: scenario[:teacher][:id],
        active: false
      )
      inactive_assessment = Assessment.create(
        course_id: scenario[:course][:id],
        active: false,
        name: 'Inactive Assessment',
        description: 'Should not appear',
        start_time_evaluation: Time.now,
        end_time_evaluation: Time.now,
        start_time_feedback: Time.now,
        end_time_feedback: Time.now,
        grade_system: 'chilean',
        grade_parameter_1: 60
      )
      login_as(scenario[:teacher])

      get '/'

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Active assigned courses')
      expect(last_response.body).to include(scenario[:course][:name])
      expect(last_response.body).to include(scenario[:assessment][:name])
      expect(last_response.body).to include("/assessment/#{scenario[:assessment][:id]}")
      expect(last_response.body).to include('Lead teacher')
      expect(last_response.body).not_to include(inactive_course[:name])
      expect(last_response.body).not_to include(inactive_assessment[:name])
    end

    it 'shows active courses assigned to an assistant teacher' do
      scenario = create_course_scenario
      AssistantTeacher.create(course_id: scenario[:course][:id], teacher_id: scenario[:assistant][:id])
      inactive_course = Course.create(
        name: 'Inactive assistant course',
        institution_id: default_institution_id,
        teacher_id: scenario[:teacher][:id],
        active: false
      )
      AssistantTeacher.create(course_id: inactive_course[:id], teacher_id: scenario[:assistant][:id])
      login_as(scenario[:assistant])

      get '/'

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Active assigned courses')
      expect(last_response.body).to include(scenario[:course][:name])
      expect(last_response.body).to include(scenario[:assessment][:name])
      expect(last_response.body).to include("/assessment/#{scenario[:assessment][:id]}")
      expect(last_response.body).to include('Assistant teacher')
      expect(last_response.body).not_to include(inactive_course[:name])
    end

    it 'shows every active course to an administrator, including courses owned by other teachers' do
      scenario = create_course_scenario
      administrator = create_user(login: 'dashboard_admin', role_id: 'administrator', name: 'Administrator')
      login_as(administrator)

      get '/'

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include(scenario[:course][:name])
      expect(last_response.body).to include("/course/#{scenario[:course][:id]}")
      expect(last_response.body).to include('Administrator')
    end
  end
end

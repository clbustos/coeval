require_relative '../spec_helper'
require 'nokogiri'

RSpec.describe 'Assessment schedule actions' do
  before do
    @now = Time.local(2026, 10, 23, 12, 0, 0)
    allow(Time).to receive(:now) { @now }
    @scenario = create_course_scenario
    @assessment = @scenario[:assessment]
  end

  def schedule(action)
    post "/assessment/#{@assessment[:id]}/schedule/#{action}"
    @assessment.refresh
  end

  it 'opens entry and shifts existing feedback dates by one week' do
    login_as(@scenario[:teacher])
    start_feedback = @assessment[:start_time_feedback]
    schedule('open_evaluation')
    expect(last_response).to be_redirect
    expect(@assessment[:start_time_evaluation]).to eq(@now - 3600)
    expect(@assessment[:end_time_evaluation]).to eq(@now + 604800)
    expect(@assessment[:start_time_feedback]).to eq([start_feedback + 604800, @now + 604800].max)
    expect(@assessment[:end_time_feedback]).to be > @assessment[:start_time_feedback]
    expect(@assessment.evaluation_moment?).to be(true)
  end

  it 'closes entry immediately and blocks an already open peer evaluation form' do
    @assessment.update(start_time_feedback: @now + 7200, end_time_feedback: @now + 10800)
    student = @scenario.fetch(:student)
    peer = @scenario.fetch(:peer)
    response = @assessment.student_assessments.where(student_from: student.id, student_to: peer.id).first
    response.update(complete: false)
    form_path = "/assessment/#{@assessment.id}/from/#{student.id}/to/#{peer.id}"
    login_as(student)
    get form_path
    expect(last_response).to be_ok

    login_as(@scenario.fetch(:teacher))
    original = @assessment.values.dup
    schedule('close_evaluation')
    expect(last_response).to be_redirect
    expect(@assessment.values).to eq(original.merge(end_time_evaluation: @now))
    expect(@assessment.evaluation_moment?).to be(false)

    login_as(student)
    get form_path
    expect(last_response.status).to eq(403)
    post '/assessment/receive_response', assessment_id: @assessment.id, student_from: student.id,
      student_to: peer.id, criterion_1: '1', save_and_submit: '1'
    expect(last_response.status).to eq(403)
    expect(response.refresh[:complete]).to be(false)
  end

  it 'repairs expired and reversed feedback dates when reopening evaluation' do
    login_as(@scenario[:teacher])
    @assessment.update(end_time_evaluation:@now - 86400,
                       start_time_feedback:@now - 604800 * 3,
                       end_time_feedback:@now - 604800 * 4)
    schedule('open_evaluation')
    expect(@assessment[:end_time_evaluation]).to eq(@now + 604800)
    expect(@assessment[:start_time_feedback]).to eq(@assessment[:end_time_evaluation])
    expect(@assessment[:end_time_feedback]).to eq(@assessment[:start_time_feedback] + 604800)
  end

  it 'rejects closing feedback before it starts' do
    login_as(@scenario[:teacher])
    @assessment.update(start_time_feedback:@now + 86400, end_time_feedback:@now + 172800)
    original = @assessment.values.dup
    post "/assessment/#{@assessment[:id]}/schedule/close_feedback", {},
         'HTTP_REFERER' => "/assessment/#{@assessment[:id]}"
    expect(last_response).to be_redirect
    expect(@assessment.refresh.values).to eq(original)
  end

  it 'preserves unset feedback dates when opening entry' do
    login_as(@scenario[:teacher])
    @assessment.update(start_time_feedback:nil, end_time_feedback:nil)
    schedule('open_evaluation')
    expect(@assessment[:start_time_feedback]).to be_nil
    expect(@assessment[:end_time_feedback]).to be_nil
  end

  it 'closes evaluation immediately and opens feedback for one week' do
    login_as(@scenario[:teacher])
    @assessment.update(start_time_feedback: @now + 7200, end_time_feedback: @now + 10800)
    expect(@assessment.evaluation_moment?).to be(true)
    expect(@assessment.feedback_moment?).to be(false)

    schedule('open_feedback')
    expect(last_response).to be_redirect
    expect(@assessment[:end_time_evaluation]).to eq(@now)
    expect(@assessment[:start_time_feedback]).to eq(@now)
    expect(@assessment[:end_time_feedback]).to eq(@now + 604800)
    expect(@assessment.evaluation_moment?).to be(false)
    expect(@assessment.feedback_moment?).to be(true)
  end

  it 'closes feedback without changing the other dates' do
    login_as(@scenario[:teacher])
    @assessment.update(start_time_evaluation:@now - 10800, end_time_evaluation:@now - 7200,
                       start_time_feedback:@now - 3600)
    original = @assessment.values.dup
    schedule('close_feedback')
    expect(@assessment.values).to eq(original.merge(end_time_feedback:@now))
  end

  it 'changes only the selected assessment for each action' do
    login_as(@scenario[:teacher])
    other = Assessment.create(@assessment.values.reject { |key, _| key == :id }.merge(name:'Assessment B'))
    original = other.values.dup
    course_original = @scenario[:course].values.dup

    %w[open_evaluation close_evaluation open_feedback close_feedback].each do |action|
      @now += 60
      schedule(action)
      expect(last_response).to be_redirect
      expect(last_response.location).to end_with("/assessment/#{@assessment[:id]}")
      expect(other.refresh.values).to eq(original)
      expect(@scenario[:course].refresh.values).to eq(course_original)
    end
  end

  it 'keeps schedule actions in the assessment detail rather than course views' do
    login_as(@scenario[:teacher])
    ["/course/#{@scenario[:course][:id]}", "/course/#{@scenario[:course][:id]}/assessments", '/assessments'].each do |path|
      get path
      expect(last_response.status).to eq(200)
      expect(last_response.body).not_to include('/schedule/')
    end
  end

  it 'allows the system administrator' do
    admin = create_user(login:'admin', role_id:'administrator')
    login_as(admin)
    schedule('open_feedback')
    expect(last_response).to be_redirect
  end

  it 'rejects students, assistants and teachers of other courses' do
    AssistantTeacher.create(course_id:@scenario[:course][:id], teacher_id:@scenario[:assistant][:id])
    other_teacher = create_user(login:'other_teacher', role_id:'teacher')
    [@scenario[:student], @scenario[:assistant], other_teacher].each do |user|
      clear_cookies
      login_as(user)
      original = @assessment.values.dup
      %w[open_evaluation close_evaluation open_feedback close_feedback].each do |action|
        schedule(action)
        expect(last_response.status).to eq(403)
        expect(@assessment.values).to eq(original)
      end
      get "/assessment/#{@assessment[:id]}"
      expect(last_response.body).not_to include('/schedule/open_evaluation')
    end
  end

  it 'shows only the schedule buttons relevant to each period' do
    login_as(@scenario[:teacher])
    path = "/assessment/#{@assessment.id}"
    @assessment.update(start_time_evaluation: @now + 60, end_time_evaluation: @now + 120,
                       start_time_feedback: @now + 180, end_time_feedback: @now + 240)
    @now += 30

    [
      %w[open_evaluation open_feedback],
      %w[close_evaluation open_feedback],
      %w[open_evaluation open_feedback],
      %w[open_evaluation close_feedback],
      %w[open_evaluation open_feedback]
    ].each do |expected_actions|
      get path
      expect(last_response).to be_ok
      forms = Nokogiri::HTML(last_response.body).css("form[action^='#{path}/schedule/']")
      expect(forms.map { |form| form['action'] }).to match_array(
        expected_actions.map { |action| "#{path}/schedule/#{action}" }
      )
      @now += 60
    end
  end
end

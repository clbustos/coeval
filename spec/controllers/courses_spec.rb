# encoding: UTF-8

require_relative '../spec_helper'
require 'nokogiri'

RSpec.describe 'Courses controller' do
  describe 'GET /courses' do
    it 'requires course_view authorization' do
      user = create_user(login: 'student1', role_id: 'student')
      login_as(user)

      get '/courses'

      expect(last_response.status).to eq(403)
    end
  end

  describe 'POST /course/new/edit' do
    it 'creates a course with the selected lead and assistant teachers' do
      scenario = create_course_scenario
      login_as(scenario[:teacher])

      post '/course/new/edit',
           name: 'New Course',
           description: 'Created from spec',
           institution: default_institution_id.to_s,
           teacher: scenario[:teacher][:id].to_s,
           active: 'on',
           assistant_teacher: { scenario[:assistant][:id].to_s => 'on' }

      created_course = Course[name: 'New Course']
      expect(last_response).to be_redirect
      expect(last_response.location).to include("/course/#{created_course[:id]}")
      expect(created_course[:description]).to eq('Created from spec')
      expect(created_course[:active]).to eq(true)
      expect(created_course.assistant_teachers.map(:id)).to contain_exactly(scenario[:assistant][:id])
    end
  end

  describe 'administrator course management' do
    it 'shows management actions for a course owned by another teacher' do
      scenario = create_course_scenario
      administrator = create_user(login: 'course_admin_view', role_id: 'administrator')
      login_as(administrator)

      get "/course/#{scenario[:course][:id]}"

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("/course/#{scenario[:course][:id]}/edit")
      expect(last_response.body).to include("/course/#{scenario[:course][:id]}/excel")
    end

    it 'allows an administrator to edit a course owned by another teacher' do
      scenario = create_course_scenario
      administrator = create_user(login: 'course_admin', role_id: 'administrator')
      login_as(administrator)

      post "/course/#{scenario[:course][:id]}/edit",
           name: 'Course managed by administrator',
           description: scenario[:course][:description],
           institution: scenario[:course][:institution_id].to_s,
           teacher: scenario[:teacher][:id].to_s,
           active: 'on'

      expect(last_response).to be_redirect
      expect(scenario[:course].refresh[:name]).to eq('Course managed by administrator')
    end
  end

  it 'shows the assessment type in the course lists and disables it in the edit form' do
    scenario = create_course_scenario
    course = scenario[:course]
    peer = scenario[:assessment]
    product = Assessment.create(course_id: course.id, name: 'Product', product_assessment: true)
    login_as(scenario[:teacher])

    ["/course/#{course.id}", "/course/#{course.id}/assessments"].each do |path|
      get path
      expect(last_response).to be_ok
      page = Nokogiri::HTML(last_response.body)
      { peer => 'Peer assessment', product => 'Group product assessment' }.each do |assessment, type|
        link = page.at_css("a[href='/assessment/#{assessment.id}']")
        row = link.ancestors('li, tr').first
        expect(row.text).to include(type)
      end
    end

    { peer => 'Peer assessment', product => 'Group product assessment' }.each do |assessment, type|
      get "/assessment/#{assessment.id}/edit"
      expect(last_response).to be_ok
      input = Nokogiri::HTML(last_response.body).at_css('#assessment_type[disabled]')
      expect(input['value']).to eq(type)
    end
  end

  describe 'student assignment' do
    it 'searches students by name from the course page' do
      scenario = create_course_scenario
      available_student = create_user(login: 'available_student', role_id: 'student', name: 'Available Student')
      login_as(scenario[:teacher])

      get "/course/#{scenario[:course][:id]}", student_search: 'Available'

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include(available_student[:name])
    end

    it 'adds a selected student to student_courses' do
      scenario = create_course_scenario
      available_student = create_user(login: 'student_to_add', role_id: 'student', name: 'Student To Add')
      login_as(scenario[:teacher])

      post "/course/#{scenario[:course][:id]}/student_courses", user_id: available_student[:id]

      expect(last_response).to be_redirect
      expect(StudentCourse[course_id: scenario[:course][:id], student_id: available_student[:id]]).not_to be_nil
    end

    it 'adds several selected students with one Grabar button and shows locked members' do
      scenario = create_course_scenario
      course = scenario[:course]
      teacher = scenario[:teacher]
      teacher.update(language: 'es')
      available = %w[first second].map do |name|
        create_user(login: name, role_id: 'student', name: "Student #{name}")
      end
      login_as(teacher)
      path = "/course/#{course.id}/student_courses"

      get "/course/#{course.id}", student_search: 'Student'
      expect(last_response).to be_ok
      form = Nokogiri::HTML(last_response.body).at_css("form[action='#{path}']")
      expect(form.css('button[type="submit"]').map(&:text)).to eq(['Grabar'])
      expect(form.element_children.last.name).to eq('button')
      expect(form.css('input[type="checkbox"][checked][disabled]').map { |input| input['value'].to_i })
        .to match_array([scenario[:student].id, scenario[:peer].id])
      expect(form.css('input[type="checkbox"]:not([disabled])').map { |input| input['value'].to_i })
        .to match_array(available.map(&:id))

      post path, student_ids: available.map(&:id)
      expect(last_response).to be_redirect
      expect(course.students.select_map(:id))
        .to match_array(available.map(&:id) + [scenario[:student].id, scenario[:peer].id])
    end

    it 'rechecks votes before removing a student from a course and its groups' do
      scenario = create_course_scenario
      course = scenario[:course]
      student = scenario[:student]
      team = scenario[:team]
      drafts = StudentAssessment.where(team_id: team.id)
      drafts.update(complete: false, sent: nil)
      login_as(scenario[:teacher])

      path = "/course/#{course.id}/student_courses/#{student.id}/remove"
      get "/course/#{course.id}"
      page = Nokogiri::HTML(last_response.body)
      expect(page.at_css("button[data-remove-student-action='#{path}']")).not_to be_nil
      token = page.at_css('#remove-student-modal input[name="_csrf"]')['value']

      submitted = drafts.first(student_from: student.id)
      submitted.update(complete: true, sent: Time.now)
      post path, _csrf: token
      expect(last_response.status).to eq(409)
      expect(StudentCourse[course_id: course.id, student_id: student.id]).not_to be_nil
      expect(StudentTeam[team_id: team.id, student_id: student.id]).not_to be_nil
      get "/course/#{course.id}"
      expect(Nokogiri::HTML(last_response.body).at_css("button[data-remove-student-action='#{path}']")).to be_nil

      submitted.update(complete: false, sent: nil)
      post path, _csrf: token
      expect(last_response.status).to eq(303)
      expect(StudentCourse[course_id: course.id, student_id: student.id]).to be_nil
      expect(StudentTeam[team_id: team.id, student_id: student.id]).to be_nil
      expect(User[student.id]).not_to be_nil
    end

    it 'lists teams by assessment with their teacher and members' do
      scenario = create_course_scenario
      team = Team.create(
        name: 'Team Alpha',
        assessment_id: scenario[:assessment][:id],
        teacher_id: scenario[:teacher][:id]
      )
      StudentTeam.create(team_id: team[:id], student_id: scenario[:student][:id])
      StudentTeam.create(team_id: team[:id], student_id: scenario[:peer][:id])
      login_as(scenario[:teacher])

      get "/course/#{scenario[:course][:id]}"

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Assessment A')
      expect(last_response.body).to include('Team Alpha')
      expect(last_response.body).to include('Teacher')
      expect(last_response.body).to include('Student One')
      expect(last_response.body).to include('Peer Student')
    end
  end

  describe 'assistant teacher course access' do
    it 'shows only the teams assigned to the assistant' do
      scenario = create_course_scenario
      AssistantTeacher.create(course_id:scenario[:course][:id], teacher_id:scenario[:assistant][:id])
      assistant_team=Team.create(
        name:'Assistant Team',
        assessment_id:scenario[:assessment][:id],
        teacher_id:scenario[:assistant][:id]
      )
      StudentTeam.create(team_id:assistant_team[:id], student_id:scenario[:student][:id])
      login_as(scenario[:assistant])

      get "/course/#{scenario[:course][:id]}"

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Assessment A')
      expect(last_response.body).to include('Assistant Team')
      expect(last_response.body).not_to include('Team A')
    end

    it 'denies access to courses not assigned to the assistant' do
      scenario = create_course_scenario
      login_as(scenario[:assistant])

      get "/course/#{scenario[:course][:id]}"

      expect(last_response.status).to eq(403)
    end

    it 'lets an assistant with monitor permission see every team in the assigned course' do
      scenario = create_course_scenario
      AssistantTeacher.create(course_id:scenario[:course][:id], teacher_id:scenario[:assistant][:id])
      Team.create(
        name:'Assistant Team',
        assessment_id:scenario[:assessment][:id],
        teacher_id:scenario[:assistant][:id]
      )
      Role['guest'].add_auth_to(Authorization['course_assistant_monitor'])
      login_as(scenario[:assistant])

      get "/course/#{scenario[:course][:id]}"

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Team A')
      expect(last_response.body).to include('Assistant Team')
    end
  end

  describe 'POST /course/:id/assessments' do
    it 'creates an assessment for the course' do
      scenario = create_course_scenario
      login_as(scenario[:teacher])

      post "/course/#{scenario[:course][:id]}/assessments",
           name: 'New Assessment',
           description: 'Created from course',
           grade_system: 'chilean',
           grade_parameter_1: '60',
           active: 'on'

      assessment = Assessment[name: 'New Assessment']
      expect(last_response).to be_redirect
      expect(last_response.location).to include("/assessment/#{assessment[:id]}")
      expect(assessment[:course_id]).to eq(scenario[:course][:id])
      expect(assessment[:start_time_feedback]).to eq(assessment[:end_time_evaluation])
      expect(assessment[:start_time_feedback]).to eq(assessment[:start_time_evaluation] + 30 * 24 * 60 * 60)
      expect(assessment[:end_time_feedback]).to eq(assessment[:start_time_evaluation] + 60 * 24 * 60 * 60)
      expect(assessment.feedback_moment?).to be(false)
    end
  end

  describe 'GET /course/:id/assessment/new' do
    it 'moves the new assessment form to its own page' do
      scenario = create_course_scenario
      login_as(scenario[:teacher])

      get "/course/#{scenario[:course][:id]}"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("/course/#{scenario[:course][:id]}/assessment/new")
      expect(last_response.body).not_to include("action='/course/#{scenario[:course][:id]}/assessments'")

      get "/course/#{scenario[:course][:id]}/assessment/new"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("action='/course/#{scenario[:course][:id]}/assessments'")
      expect(last_response.body).to include("name='name'")
    end

    it 'denies access to assistant teachers' do
      scenario = create_course_scenario
      AssistantTeacher.create(course_id:scenario[:course][:id], teacher_id:scenario[:assistant][:id])
      login_as(scenario[:assistant])

      get "/course/#{scenario[:course][:id]}/assessment/new"

      expect(last_response.status).to eq(403)
    end
  end

  describe 'GET /course/:id/excel' do
    it 'moves Excel import and export to a dedicated page' do
      scenario = create_course_scenario
      login_as(scenario[:teacher])

      get "/course/#{scenario[:course][:id]}"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("/course/#{scenario[:course][:id]}/excel")
      expect(last_response.body).not_to include("action='/course/excel_import'")

      get "/course/#{scenario[:course][:id]}/excel"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Excel Import / Export')
      expect(last_response.body).to include("/course/#{scenario[:course][:id]}/users_batch_edition/excel_export")
      expect(last_response.body).to include("action='/course/excel_import'")
    end

    it 'denies the Excel page to assistant teachers' do
      scenario = create_course_scenario
      AssistantTeacher.create(course_id:scenario[:course][:id], teacher_id:scenario[:assistant][:id])
      login_as(scenario[:assistant])

      get "/course/#{scenario[:course][:id]}/excel"

      expect(last_response.status).to eq(403)
    end
  end

  describe 'GET /course/:id/assessments' do
    it 'lists assessments for the course' do
      scenario = create_course_scenario
      login_as(scenario[:teacher])

      get "/course/#{scenario[:course][:id]}/assessments"

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Assessment A')
      expect(last_response.body).to include('Course A')
    end
  end

  describe 'GET /course/:id/response_detail' do
    it 'requires course_admin authorization' do
      scenario = create_course_scenario
      login_as(scenario[:assistant])

      get "/course/#{scenario[:course][:id]}/response_detail"

      expect(last_response.status).to eq(403)
    end
  end

  describe 'GET /course/:id/users_batch_edition/excel_export' do
    it 'exports a complete import template when the course has no students' do
      require 'simple_xlsx_reader'
      SimpleXlsxReader.configuration.auto_slurp = true
      scenario = create_course_scenario
      StudentCourse.where(course_id: scenario[:course][:id]).delete
      login_as(scenario[:teacher])

      get "/course/#{scenario[:course][:id]}/users_batch_edition/excel_export"

      expect(last_response.status).to eq(200)
      tempfile = Tempfile.new(['empty-course-template', '.xlsx'])
      begin
        tempfile.binmode
        tempfile.write(last_response.body)
        tempfile.close
        sheet = SimpleXlsxReader.open(tempfile.path).sheets.first
        expect(sheet.headers).to eq(%w[login email language name password assessment team assistant_teacher])
        expect(sheet.data).to be_empty
      ensure
        tempfile.unlink
      end
    end
  end

  describe 'POST /course/excel_import' do
    def course_import_file(headers, rows = [])
      require 'caxlsx'
      tempfile = Tempfile.new(['course-import', '.xlsx'])
      package = Axlsx::Package.new
      package.workbook.add_worksheet(name: 'Users') do |sheet|
        sheet.add_row(headers)
        rows.each { |row| sheet.add_row(row) }
      end
      package.serialize(tempfile.path)
      tempfile
    end

    it 'reports missing headers without raising a NameError' do
      scenario = create_course_scenario
      administrator = create_user(login: 'excel_admin', role_id: 'administrator')
      login_as(administrator)
      tempfile = course_import_file(['unrelated'])

      post '/course/excel_import',
           course_id: scenario[:course][:id],
           file: Rack::Test::UploadedFile.new(tempfile.path, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')

      expect(last_response).to be_redirect
      expect(last_response.location).to include("/course/#{scenario[:course][:id]}/excel")
      follow_redirect!
      expect(last_response.body).to include('Missing fields:email, name')
    ensure
      tempfile&.unlink
    end

    it 'accepts case-insensitive headers and the E-mail spelling' do
      scenario = create_course_scenario
      administrator = create_user(login: 'excel_admin', role_id: 'administrator')
      login_as(administrator)
      tempfile = course_import_file(
        ['E-mail', 'Name', 'Language', 'Password', 'Login'],
        [["new.student@example.test\u00a0", 'New Student', 'Español', 'password', "new.student\u00a0"]]
      )

      post '/course/excel_import',
           course_id: scenario[:course][:id],
           file: Rack::Test::UploadedFile.new(tempfile.path, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')

      expect(last_response).to be_redirect
      student = User[email: 'new.student@example.test']
      expect(student).not_to be_nil
      expect(student[:login]).to eq('new.student')
      expect(student[:language]).to eq('es')
      expect(StudentCourse[course_id: scenario[:course][:id], student_id: student[:id]]).not_to be_nil
    ensure
      tempfile&.unlink
    end
  end
end

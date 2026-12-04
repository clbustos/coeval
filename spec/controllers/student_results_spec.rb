# encoding: UTF-8

require_relative '../spec_helper'
require 'nokogiri'

RSpec.describe 'Student result presentation' do
  describe 'GET /team/:id/student/:student_id' do
    it 'shows the selected student quantitative feedback' do
      scenario = create_course_scenario
      login_as(scenario[:teacher])

      get "/team/#{scenario[:team][:id]}/student/#{scenario[:student][:id]}"

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Student One')
      expect(last_response.body).to include('Collaboration')
      expect(last_response.body).to include('7.0 (100%)')
    end

    it 'requires assessment_view authorization' do
      scenario = create_course_scenario
      login_as(scenario[:student])

      get "/team/#{scenario[:team][:id]}/student/#{scenario[:student][:id]}"

      expect(last_response.status).to eq(403)
    end
  end

  describe 'team distribution' do
    it 'confirms removal from an unvoted group and discards the associated drafts' do
      scenario = create_course_scenario
      team = scenario[:team]
      student = scenario[:student]
      peer = scenario[:peer]
      drafts = StudentAssessment.where(team_id: team.id)
      drafts.update(complete: false, sent: nil)
      peer_draft = drafts.first(student_from: peer.id, student_to: peer.id)
      login_as(scenario[:teacher])

      assessment_path = "/assessment/#{scenario[:assessment].id}"
      path = "#{assessment_path}/teams/#{team.id}/students/#{student.id}/remove"
      get assessment_path
      page = Nokogiri::HTML(last_response.body)
      button = page.at_css("button[data-remove-student-action='#{path}']")
      expect(button['data-toggle']).to eq('modal')
      expect(button['data-remove-student-message']).to include(student[:name])
      token = page.at_css('#remove-student-modal input[name="_csrf"]')['value']

      post path
      expect(last_response.status).to eq(403)
      expect(StudentTeam[team_id: team.id, student_id: student.id]).not_to be_nil

      post path, _csrf: token
      expect(last_response.status).to eq(303)
      expect(StudentTeam[team_id: team.id, student_id: student.id]).to be_nil
      expect(StudentCourse[course_id: scenario[:course].id, student_id: student.id]).not_to be_nil
      expect(drafts.select_map(:id)).to eq([peer_draft.id])
    end

    it 'creates teams and moves course students into the selected team' do
      scenario = create_course_scenario
      login_as(scenario[:teacher])

      StudentAssessment.where(team_id: scenario[:team].id).update(complete: false, sent: nil)
      post "/assessment/#{scenario[:assessment][:id]}/teams", name: 'Team B'
      team_b = Team[name: 'Team B', assessment_id: scenario[:assessment][:id]]

      post "/assessment/#{scenario[:assessment][:id]}/student_teams",
           student_ids: [scenario[:student][:id], scenario[:peer][:id]],
           team_id: team_b[:id]

      expect(last_response).to be_redirect
      expect(StudentTeam[team_id: team_b[:id], student_id: scenario[:student][:id]]).not_to be_nil
      expect(StudentTeam[team_id: team_b[:id], student_id: scenario[:peer][:id]]).not_to be_nil
      expect(StudentTeam[team_id: scenario[:team][:id], student_id: scenario[:student][:id]]).to be_nil
    end
  end
end

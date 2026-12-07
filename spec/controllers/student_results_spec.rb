# encoding: UTF-8

require_relative '../spec_helper'
require 'nokogiri'

RSpec.describe 'Student result presentation' do
  describe 'GET /team/:id/student/:student_id' do
    it 'shows the selected student quantitative feedback' do
      scenario = create_course_scenario
      login_as(scenario[:teacher])

      team_path = "/team/#{scenario[:team].id}"
      detail_path = "#{team_path}/student/#{scenario[:student].id}"
      get team_path
      expect(last_response.status).to eq(200)
      page = Nokogiri::HTML(last_response.body)
      expect(page.at_css("tbody a[href$='#{detail_path}']").text).to eq('Student One')

      get detail_path

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Student One')
      expect(last_response.body).to include('Collaboration')
      expect(last_response.body).to include('7.0 (100%)')
    end

    it 'requires staff authorization' do
      scenario = create_course_scenario
      login_as(scenario[:student])

      get "/team/#{scenario[:team][:id]}/student/#{scenario[:student][:id]}"

      expect(last_response.status).to eq(403)
    end
  end

  describe 'team distribution' do
    it 'confirms removal from a group with completed votes and returns to team distribution' do
      scenario = create_course_scenario
      team = scenario[:team]
      student = scenario[:student]
      peer = scenario[:peer]
      votes = StudentAssessment.where(team_id: team.id)
      votes.where(student_from: peer.id, student_to: student.id).update(complete: false, sent: nil)
      peer_vote = votes.first(student_from: peer.id, student_to: peer.id)
      login_as(scenario[:teacher])

      assessment_path = "/assessment/#{scenario[:assessment].id}"
      detail_path = "/team/#{team.id}/student/#{student.id}"
      remove_path = "#{detail_path}/remove"
      get assessment_path
      page = Nokogiri::HTML(last_response.body)
      expect(page.at_css("a[href$='#{detail_path}?return_to=assessment']").text).to eq(student[:name])

      get detail_path, return_to: 'assessment'
      expect(last_response.status).to eq(200)
      tables = Nokogiri::HTML(last_response.body).css('section table')
      expect(tables.map { |table| table.css('thead th').map(&:text) }).to eq(
        [%w[Student Status Collaboration], %w[Evaluator Status Collaboration]]
      )
      expect(tables[0].css('tbody tr').last.css('th, td').map(&:text)).to eq(['Peer Student', 'Complete', '5'])
      expect(tables[1].css('tbody tr').last.css('th, td').map(&:text)).to eq(['Peer Student', 'Incomplete', '5'])

      get remove_path, return_to: 'assessment'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('permanently deleted', student[:name])
      token = Nokogiri::HTML(last_response.body).at_css('input[name="_csrf"]')['value']
      expect(votes.count).to eq(4)

      post remove_path
      expect(last_response.status).to eq(403)
      expect(StudentTeam[team_id: team.id, student_id: student.id]).not_to be_nil

      post remove_path, _csrf: token, return_to: 'assessment'
      expect(last_response.status).to eq(303)
      expect(last_response.location).to end_with("#{assessment_path}?teams=open#assessment-teams")
      expect(StudentTeam[team_id: team.id, student_id: student.id]).to be_nil
      expect(StudentCourse[course_id: scenario[:course].id, student_id: student.id]).not_to be_nil
      expect(votes.select_map(:id)).to eq([peer_vote.id])
      expect(AssessmentResponse.select_map(:student_assessment_id)).to eq([peer_vote.id])

      get detail_path
      expect(last_response.status).to eq(404)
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

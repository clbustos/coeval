# Coeval
# https://github.com/clbustos/coeval
# Copyright (c) 2023, Claudio Bustos Navarrete
# All rights reserved.
# Licensed BSD 3-Clause License
# See LICENSE file for more information


# @!group Teams


get '/teams' do
  halt 403 unless auth_to('assessment_admin')

  @teams=Team.order(:assessment_id, :name)

  haml :teams, escape_html: false
end

get '/team/:id' do |id|
  load_team(id)
  @show_student_details = @can_manage_team || !@assessment[:product_assessment]
  @user_names=@team.users.to_hash(:id, :name)
  @gs=Coeval::GradingSystem.new(@assessment)

  haml "assessments/team".to_sym, escape_html: false
end

helpers do
  def load_team(team_id)
    halt 403 unless auth_to('assessment_view') || auth_to('assessment_admin')
    @user = User[session['user_id']]
    halt 403 unless @user && @user[:active]

    @team = Team[team_id] || halt(404)
    @assessment = @team.assessment
    @can_manage_team = can_manage_course_assessments?(@assessment.course)

    can_view = if @assessment[:product_assessment]
      auth_to('assessment_admin')
    else
      @can_manage_team || (auth_to('assessment_view') &&
        assistant_visible_team_ids_for(@assessment, @user.id).include?(@team.id))
    end
    halt 403 unless can_view
  end

  def load_team_student(team_id, student_id)
    load_team(team_id)
    @can_remove_student = @can_manage_team
    halt 403 if @assessment[:product_assessment] && !@can_remove_student
    @student = @team.users.where(id: student_id).first || halt(404)

    @student_detail_path = "/team/#{@team.id}/student/#{@student.id}"
    @return_to = params['return_to'] == 'assessment' ? 'assessment' : 'team'
    @student_detail_url = url("#{@student_detail_path}?return_to=#{@return_to}")
    @return_url = if @return_to == 'assessment'
                    url("/assessment/#{@assessment.id}?teams=open#assessment-teams")
                  else
                    url("/team/#{@team.id}")
                  end
  end
end

get '/team/:id/student/:student_id' do |id, student_id|
  load_team_student(id, student_id)
  @vote_criteria = @assessment.criteria_structure.to_h do |criterion|
    [criterion[:criterion_id], criterion[:criterion_name]]
  end

  if @assessment[:product_assessment]
    group_products = Coeval::GroupProducts.new(@assessment)
    @product_team_names = group_products.teams.transform_values { |team| team[:name] }
    @product_votes_sent = group_products.student_reviews(@team.id, @student.id).order(:id).all
    @product_votes_received = group_products.reviews.where(team_id: @team.id).order(:id).all
    reviews = @product_votes_sent | @product_votes_received
    @product_reviewer_names = User.where(id: reviews.map { |review| review[:reviewer_id] }.uniq)
                                  .to_hash(:id, :name)
    @product_responses = group_products.response_values(reviews.map { |review| review[:id] })
  else
    votes = @team.student_assessments_for(@student.id).order(:id).all
    @votes_sent = votes.select { |vote| vote[:student_from] == @student.id }
    @votes_received = votes.select { |vote| vote[:student_to] == @student.id }

    participant_ids = votes.flat_map { |vote| [vote[:student_from], vote[:student_to]] }.uniq
    @participant_names = User.where(id: participant_ids).to_hash(:id, :name)
    responses = AssessmentResponse.where(student_assessment_id: votes.map(&:id)).all
    @responses_by_vote = responses.group_by { |response| response[:student_assessment_id] }
                                  .transform_values { |items| items.to_h { |item| [item[:criterion_id], item] } }
    extra_ids = responses.map { |response| response[:criterion_id] }.uniq - @vote_criteria.keys
    @vote_criteria.merge!(Criterion.where(id: extra_ids).order(:id).to_hash(:id, :name)) unless extra_ids.empty?
  end

  haml :'assessments/student_in_team', escape_html: false
end

get '/team/:id/student/:student_id/remove' do |id, student_id|
  load_team_student(id, student_id)
  halt 403 unless @can_remove_student

  haml :'assessments/remove_team_student', escape_html: false
end

post '/team/:id/student/:student_id/remove' do |id, student_id|
  load_team_student(id, student_id)
  halt 403 unless @can_remove_student
  validate_group_product_token!

  $db.transaction do
    @assessment.lock!
    halt 404 if StudentTeam.where(team_id: @team.id, student_id: @student.id).empty?

    if @assessment[:product_assessment]
      Coeval::GroupProducts.new(@assessment).student_reviews(@team.id, @student.id).delete
    end

    Team.remove_student_from_teams(@student.id, [@team.id], include_completed: true)
  end

  add_message(t(:Student_removed_from_team))
  redirect @return_url, 303
end

# @!endgroup

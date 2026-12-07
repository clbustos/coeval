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
  halt 403 unless auth_to('assessment_admin')
  @user=User[session["user_id"]]
  @team=Team[id]
  @user_names=@team.users.to_hash(:id, :name)
  @gs=Coeval::GradingSystem.new(@team.assessment)


  raise Coeval::NoTeamIdError, id if !@team

  assessment = @team.assessment
  course_manager = can_manage_course_assessments?(assessment.course)
  locked_team_ids = Team.ids_with_votes([@team.id]) if course_manager
  @can_remove_members = Coeval::ControllersPermits.can_remove_team_student?(
    course_manager: course_manager, team_id: @team.id, locked_team_ids: locked_team_ids
  )
  @show_student_previews = Coeval::ControllersPermits.can_preview_team_students?(@team, course_manager: course_manager) do
    assistant_visible_team_ids_for(assessment, session['user_id'])
  end

  haml "assessments/team".to_sym, escape_html: false
end

get '/team/:id/student/:student_id' do |id, student_id|
  halt 403 unless auth_to('assessment_admin')
  @user=User[session["user_id"]]
  @team=Team[id]
  @user_names=@team.users.to_hash(:id, :name)
  @student=User[student_id]
  @assessment=@team.assessment
  raise Coeval::NoTeamIdError, id if !@team
  raise Coeval::NoUserIdError, student_id if !@student



#  @gs=Coeval::GradingSystem.new(@team.assessment)

  @udi=UserDashboardInfo.new(@user)



  haml "assessments/student_in_team".to_sym, escape_html: false
end



# @!endgroup

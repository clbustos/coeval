# Coeval
# https://github.com/clbustos/coeval
# Copyright (c) 2023, Claudio Bustos Navarrete
# All rights reserved.
# Licensed BSD 3-Clause License
# See LICENSE file for more information


require_relative '../lib/coeval/excel_export'

# @!group Assessments

helpers do
  def can_manage_course_assessments?(course)
    user = User[session['user_id']] if session['user']
    Coeval::ControllersPermits.can_manage_course_assessments?(course, user, authorized: method(:auth_to))
  end

  def assessment_criterion_orders
    submitted = params.fetch('criterion', {})
    halt 422, t(:Assessment_criteria_invalid) unless submitted.is_a?(Hash)

    known_ids = Criterion.where(id: submitted.keys).select_map(:id)
    submitted.to_h do |id, value|
      raw = value.to_s.strip
      order = CriterionLevel.parse_points(raw)
      unless known_ids.include?(id) && (raw.empty? || order)
        halt 422, t(:Assessment_criteria_invalid)
      end
      [id, order]
    end
  end
end

ASSESSMENT_DATETIME_FIELDS=[:start_time_evaluation, :end_time_evaluation, :start_time_feedback, :end_time_feedback]

def assessment_datetime_values(params)
  require 'time'
  separate = @assessment[:product_assessment] && params['separate_product_deadlines'] == '1'
  fields = ASSESSMENT_DATETIME_FIELDS
  fields += [:end_time_staff_evaluation] if separate
  options = { separate_product_deadlines: separate, end_time_staff_evaluation: nil }
  fields.each do |field|
    field_name=field.to_s
    options[field]=if !params["#{field_name}_nil"].nil? or params[field_name].to_s.strip.empty?
                nil
              else
                Coeval::TimeZone.parse(params[field_name], @assessment.course.timezone)
              end
  end
  if @assessment[:product_assessment]
    deadlines = options.values_at(:end_time_evaluation, :end_time_staff_evaluation).compact
    if deadlines.any? && (options[:start_time_feedback] == deadlines.max ||
                          (options[:start_time_feedback].nil? && (separate || !params['start_time_feedback_nil'])))
      options[:start_time_feedback] = Assessment.product_feedback_start(*deadlines)
    end
  end
  options
rescue ArgumentError, TZInfo::PeriodNotFound, TZInfo::AmbiguousTime
  add_message(t(:Invalid_local_datetime), :error)
  redirect back
end

def valid_assessment_datetime_order?(values)
  if values[:separate_product_deadlines]
    staff_end = values[:end_time_staff_evaluation]
    return false unless staff_end && values[:end_time_evaluation]
    return false if values[:start_time_evaluation] && staff_end <= values[:start_time_evaluation]
    feedback = values[:start_time_feedback] || values[:end_time_feedback]
    return false if feedback && staff_end > feedback
  end
  fixed_values=ASSESSMENT_DATETIME_FIELDS.map {|field| values[field]}.compact
  ordered = fixed_values.each_cons(2).all? {|previous_value, next_value| next_value>=previous_value}
  ordered && [[:start_time_evaluation, :end_time_evaluation],
              [:start_time_feedback, :end_time_feedback]].all? do |start_field, end_field|
    values[start_field].nil? || values[end_field].nil? || values[end_field] > values[start_field]
  end
end

def halt_invalid_assessment_datetime_order(values)
  return if valid_assessment_datetime_order?(values)

  add_message(t(:Assessment_datetime_order_error), :error)
  redirect back
end

def assistant_visible_team_ids_for(assessment, user_id)
  Coeval::ControllersPermits.assistant_visible_team_ids_for(
    assessment, user_id, eligible: assistant_can_access_assessment?(assessment, user_id),
    authorized: method(:auth_to)
  )
end

def assistant_can_access_assessment?(assessment, user_id)
  !AssistantTeacher[course_id:assessment[:course_id], teacher_id:user_id].nil? && assessment.course[:active]
end

def course_assistant_for_assessment?(assessment, user_id)
  assessment.course[:teacher_id].to_i!=user_id.to_i &&
    !AssistantTeacher[course_id:assessment[:course_id], teacher_id:user_id].nil?
end


def student_for_assessment_preview(assessment, student_id)
  manager = can_manage_course_assessments?(assessment.course)
  assistant_teams = assistant_visible_team_ids_for(assessment, session['user_id'])
  halt 403 unless manager || (!assessment[:product_assessment] && assistant_teams.any?)

  student = User[student_id]
  halt 404 unless student && StudentCourse[course_id: assessment[:course_id], student_id: student.id]
  unless manager
    halt 403 if StudentTeam.where(team_id: assistant_teams, student_id: student.id).empty?
  end

  student
end

get '/assessment/:id/student/:student_id/preview/:section' do |id, student_id, section|
  halt 404 unless %w[survey feedback].include?(section)
  @assessment = Assessment[id] || halt(404)
  @preview_student = student_for_assessment_preview(@assessment, student_id)
  if @assessment[:product_assessment]
    redirect url("/assessment/#{id}/products?preview_student=#{@preview_student.id}&preview_section=#{section}")
  end

  @preview_section = section
  headers 'Cache-Control' => 'private, no-store'
  haml :'assessments/student_preview', escape_html: true, layout_options: {escape_html: false}
end

get '/assessments' do
  halt 403 unless (auth_to('assessment_view'))

  @assessments=Assessment.order(:course_id, :name)
  unless auth_to('assessment_admin')
    assigned_course_ids=AssistantTeacher.where(teacher_id:session['user_id']).map(:course_id)
    active_course_ids=Course.where(id:assigned_course_ids, active:true).map(:id)
    @assessments=@assessments.where(course_id:active_course_ids)
  end
  @courses_h=Course.order(:active, :name).to_hash(:id, :name)

  haml :assessments, escape_html: false
end

get '/assessment/:id/delete' do |id|
  halt 403 unless auth_to('assessment_admin')
  @user=User[session["user_id"]]
  @assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless @assessment
  halt 403 if @assessment[:product_assessment] && !can_manage_course_assessments?(@assessment.course)
  halt 403 if course_assistant_for_assessment?(@assessment, session['user_id'])


  haml "assessments/prepare_delete".to_sym, escape_html: false
end

post '/assessment/:id/delete' do |id|
  halt 403 unless auth_to('assessment_admin')
  @user=User[session["user_id"]]
  assessment_id=params['assessment_id']
  @assessment=Assessment[assessment_id]
  raise Coeval::NoAssessmentIdError, assessment_id unless @assessment
  halt 403 if @assessment[:product_assessment] && !can_manage_course_assessments?(@assessment.course)
  halt 403 if course_assistant_for_assessment?(@assessment, session['user_id'])

  course_id=@assessment[:course_id]
  $db.transaction(rollback: :reraise) do
    @assessment.delete_complete
  end
  add_message(::I18n::t(:Assessment_deleted))

  redirect url("/course/#{course_id}")
end


def prepare_group_product_assessment_view(course, may_view)
  @staff_product_overview = Coeval::ControllersPermits.staff_product_overview?(
    course, @user, course_assistant: @assistant_assessment_access
  )
  halt 403 unless may_view || @staff_product_overview

  @can_manage_group_products = can_manage_course_assessments?(course)
  @product_participant_view = !(@staff_product_overview || @can_manage_group_products)
  if @product_participant_view
    prepare_group_products_page(@assessment.id)
    return
  end
  validate_assessment_assistant_access!

  products = Coeval::GroupProducts.new(@assessment)
  @product_titles = products.products.to_hash(:team_id, :title)
  @product_progress = products.progress_summary(@product_titles.keys) if @can_manage_group_products
  return unless @staff_product_overview

  @staff_product_teams = products.teams
  @staff_reviewed_ids = products.reviews.where(reviewer_id: @user.id, staff_review: true).select_map(:team_id)
  @staff_review_open = course[:active] && @assessment[:active] && @assessment.evaluation_moment?(staff: true)
end

def prepare_peer_assessment_view(may_view)
  halt 403 unless may_view
  validate_assessment_assistant_access!

  @gs = Coeval::GradingSystem.new(@assessment)
  @teams_summary = @assessment.teams_completation_rate
  @can_manage_peer_teams = can_manage_course_assessments?(@assessment.course)
  if @assistant_assessment_access
    @assistant_assigned_team_ids = assistant_visible_team_ids_for(@assessment, @user.id)
    @teams_summary.select! { |team_id, _team_data| @assistant_assigned_team_ids.include?(team_id) }
  end
end

def validate_assessment_assistant_access!
  halt 403 if @assistant_assessment_access && !assistant_can_access_assessment?(@assessment, @user.id)
end

get '/assessment/:id/?' do |id|
  @user = User[session['user_id']] if session['user']
  may_view = auth_to('assessment_view') || auth_to('assessment_evaluate')
  halt 403 unless @user && @user[:active]
  @assessment = Assessment[id]
  halt 403 unless @assessment || may_view
  raise Coeval::NoAssessmentIdError, id unless @assessment
  course = @assessment.course
  @assistant_assessment_access = course_assistant_for_assessment?(@assessment, @user.id)

  template = if @assessment[:product_assessment]
               prepare_group_product_assessment_view(course, may_view)
               :'assessments/group_product_view'
             else
               prepare_peer_assessment_view(may_view)
               :'assessments/peer_view'
             end

  @can_edit_assessment = Coeval::ControllersPermits.can_edit_assessment?(
    assessment_admin: auth_to('assessment_admin'), course_assistant: @assistant_assessment_access,
    product_assessment: @assessment[:product_assessment], product_manager: @can_manage_group_products
  )
  if !@product_participant_view && auth_to('assessment_admin')
    @course_students=@assessment.course.students.order(:name)
    @teams_for_assignment=@assessment.teams.order(:name).all
    if can_manage_course_assessments?(course) && !@assistant_assessment_access
      source_ids = Team.select(:assessment_id).distinct
      @team_copy_sources = Assessment.where(course_id: course.id, id: source_ids)
                                     .exclude(id: @assessment.id).order(:name, :id).all
    end
    @teams_with_votes = Team.ids_with_votes(@teams_for_assignment.map(&:id))
    @student_team_ids=$db[:student_teams]
                      .join(:teams, id: :team_id)
                      .where(assessment_id:@assessment[:id])
                      .select(:student_id, :team_id)
                      .all
                      .inject({}) {|ac,row| ac[row[:student_id]]=row[:team_id]; ac}
  end
  haml template, escape_html: false
end

get '/assessment/:id/preview' do |id|
  halt 403 unless auth_to('assessment_view')
  @assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless @assessment

  redirect url("/assessment/#{id}/products/preview/student") if @assessment[:product_assessment]

  if course_assistant_for_assessment?(@assessment, session['user_id'])
    halt 403 unless assistant_can_access_assessment?(@assessment, session['user_id'])
  end

  @structure=@assessment.criteria_structure
  haml "assessments/preview".to_sym, escape_html: false
end

get '/assessment/:id/teacher_assignation' do |id|
  halt 403 unless auth_to('assessment_admin')
  @assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless @assessment
  halt 403 if @assessment[:product_assessment] && !can_manage_course_assessments?(@assessment.course)
  halt 403 if course_assistant_for_assessment?(@assessment, session['user_id'])

  @teams=@assessment.teams.order(:name)
  course=@assessment.course
  teacher_ids=[course[:teacher_id]] + course.assistant_teachers.map(:id)
  @teachers=User.where(id:teacher_ids.uniq).order(:name)
  haml 'assessments/teacher_assignation'.to_sym, escape_html: false
end

post '/assessment/:id/teacher_assignation' do |id|
  halt 403 unless auth_to('assessment_admin')
  assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless assessment
  halt 403 if assessment[:product_assessment] && !can_manage_course_assessments?(assessment.course)
  halt 403 if course_assistant_for_assessment?(assessment, session['user_id'])

  team_ids=Array(params['team_ids']).map(&:to_i).uniq
  if team_ids.empty?
    add_message(t(:No_teams_selected), :error)
    redirect url("/assessment/#{assessment[:id]}/teacher_assignation")
  end

  teacher_id=params['teacher_id'].to_i
  course=assessment.course
  allowed_teacher_ids=([course[:teacher_id]] + course.assistant_teachers.map(:id)).map(&:to_i)
  unless allowed_teacher_ids.include?(teacher_id)
    add_message(t(:No_teacher_selected), :error)
    redirect url("/assessment/#{assessment[:id]}/teacher_assignation")
  end

  teams=assessment.teams.where(id:team_ids)
  halt 403 unless teams.count==team_ids.length

  teams.update(teacher_id:teacher_id)
  add_message(t(:Teams_assigned_to_teacher, count:team_ids.length, teacher_name:User[teacher_id][:name]))
  redirect url("/assessment/#{assessment[:id]}/teacher_assignation")
end

post '/assessment/:id/teams' do |id|
  halt 403 unless auth_to('assessment_admin')
  @assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless @assessment
  halt 403 if @assessment[:product_assessment] && !can_manage_course_assessments?(@assessment.course)
  halt 403 if course_assistant_for_assessment?(@assessment, session['user_id'])

  name=params['name'].to_s.strip
  if name.empty?
    add_message(t(:Team_without_name), :error)
    redirect back
  end

  $db.transaction do
    @assessment.lock!
    Team.find_or_create(name:name, assessment_id:@assessment[:id]) do |team|
      team.teacher_id=params['teacher_id'].to_s.empty? ? @assessment.course[:teacher_id] : params['teacher_id']
    end
  end
  add_message(t(:Team_created, team_name:name))
  redirect url("/assessment/#{@assessment[:id]}")
end

post '/assessment/:id/teams/copy' do |id|
  halt 403 unless auth_to('assessment_admin')
  validate_group_product_token!
  assessment = Assessment[id] || halt(404)
  halt 403 unless can_manage_course_assessments?(assessment.course) &&
    !course_assistant_for_assessment?(assessment, session['user_id'])

  source_id = params['source_assessment_id'].to_i
  halt 422 if source_id == assessment.id
  outcome = $db.transaction do
    locked = Assessment.where(course_id: assessment[:course_id], id: [assessment.id, source_id])
                       .order(:id).for_update.all.to_h { |item| [item.id, item] }
    source = locked[source_id] || halt(404)
    target = locked[assessment.id] || halt(404)
    source_teams = source.teams.all
    target_teams = target.teams.all
    source_students = StudentTeam.where(team_id: source_teams.map(&:id)).select_map(:student_id)
    target_students = StudentTeam.where(team_id: target_teams.map(&:id)).select_map(:student_id)

    if source_teams.empty?
      :Copy_teams_source_empty
    elsif target[:product_assessment] && Team.ids_with_votes(target_teams.map(&:id)).any?
      :Student_team_has_votes
    elsif (source_teams.map(&:name) & target_teams.map(&:name)).any? || (source_students & target_students).any?
      :Copy_teams_conflict
    else
      source_teams.each { |team| team.copy_to_assessment(target.id) }
      :Copy_teams_success
    end
  end

  add_message(t(outcome), outcome == :Copy_teams_success ? :success : :error)
  redirect url("/assessment/#{assessment.id}?teams=open#assessment-teams"), 303
end

post '/assessment/:id/student_teams' do |id|
  halt 403 unless auth_to('assessment_admin')
  @assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless @assessment
  halt 403 if @assessment[:product_assessment] && !can_manage_course_assessments?(@assessment.course)
  halt 403 if course_assistant_for_assessment?(@assessment, session['user_id'])
  team=Team[params['team_id']]
  raise Coeval::NoTeamIdError, params['team_id'] unless team
  halt 403 unless team[:assessment_id].to_i==@assessment[:id].to_i

  student_ids=Array(params['student_ids']).map(&:to_i).uniq
  if student_ids.empty?
    add_message(t(:No_students_selected), :error)
    redirect back
  end

  course_student_ids=StudentCourse.where(course_id:@assessment[:course_id], student_id:student_ids).map(:student_id)
  halt 403 unless course_student_ids.length==student_ids.length

  $db.transaction do
    @assessment.lock!
    team_ids = @assessment.teams.select_map(:id)
    assignments = StudentTeam.where(team_id: team_ids, student_id: student_ids)
    already_assigned_ids = assignments.where(team_id: team.id).select_map(:student_id)
    moving_ids = student_ids - already_assigned_ids
    unless moving_ids.empty?
      locked_team_ids = Team.ids_with_votes(team_ids)
      if locked_team_ids.include?(team.id) ||
         !assignments.where(team_id: locked_team_ids, student_id: moving_ids).empty?
        halt 409, t(:Student_team_has_votes)
      end

      assignments.where(student_id: moving_ids).delete
      moving_ids.each do |student_id|
        StudentTeam.create(team_id: team.id, student_id: student_id)
      end
    end
  end
  add_message(t(:Students_assigned_to_team, count:student_ids.length, team_name:team[:name]))
  redirect url("/assessment/#{@assessment[:id]}")
end

post '/assessment/:id/teams/:team_id/students/:student_id/remove' do |id, team_id, student_id|
  halt 403 unless auth_to('assessment_admin')
  validate_group_product_token!
  assessment = Assessment[id] || halt(404)
  halt 403 unless can_manage_course_assessments?(assessment.course)

  $db.transaction do
    assessment.lock!
    halt 404 if assessment.teams.where(id: team_id).empty? ||
      StudentTeam.where(team_id: team_id, student_id: student_id).empty?
    halt 409, t(:Student_team_has_votes) if Team.ids_with_votes([team_id]).any?
    Team.remove_student_from_teams(student_id, [team_id])
  end

  add_message(t(:Student_removed_from_team))
  path = case params['return_to']
         when 'course' then "/course/#{assessment[:course_id]}"
         when 'team' then "/team/#{team_id}"
         else "/assessment/#{assessment.id}"
         end
  redirect url(path), 303
end

get '/assessment/:id/edit' do |id|
  halt 403 unless auth_to('assessment_admin')
  @user=User[session["user_id"]]
  @assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless @assessment
  halt 403 if @assessment[:product_assessment] && !can_manage_course_assessments?(@assessment.course)
  halt 403 if course_assistant_for_assessment?(@assessment, session['user_id'])
  haml "assessments/edit".to_sym, escape_html: false
end

get '/assessment/:id/export_excel' do |id|
  assessment = Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless assessment

  if assessment[:product_assessment]
    halt 403 unless can_manage_course_assessments?(assessment.course)
    stream = Coeval::ExcelExport.group_product_assessment(assessment)
    attachment "resultados_productos_#{assessment.id}.xlsx"
    headers 'Cache-Control' => 'private, no-store'
  else
    assistant_team_ids = assistant_visible_team_ids_for(assessment, session['user_id'])
    course_assistant = course_assistant_for_assessment?(assessment, session['user_id'])
    unrestricted = auth_to('assessment_admin') && !course_assistant
    halt 403 unless unrestricted || (auth_to('assessment_view') && assistant_team_ids.any?)

    stream = Coeval::ExcelExport.peer_assessment(assessment, team_ids: unrestricted ? nil : assistant_team_ids)
    headers 'Content-Disposition' => "attachment;filename=excel_result_#{assessment.id}.xlsx"
  end

  content_type 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
  stream
end

get '/assessment/:id/duplicate' do |id|
  halt 403 unless auth_to('assessment_admin')
  @user=User[session["user_id"]]
  @assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless @assessment
  halt 403 if @assessment[:product_assessment] && !can_manage_course_assessments?(@assessment.course)
  halt 403 if course_assistant_for_assessment?(@assessment, session['user_id'])

  now = Time.now
  month = 30 * 24 * 60 * 60
  @duplicate_schedule = Assessment.new(
    course_id: @assessment[:course_id],
    start_time_evaluation: now,
    end_time_evaluation: now + month,
    product_assessment: @assessment[:product_assessment],
    separate_product_deadlines: @assessment.separate_product_deadlines?,
    end_time_staff_evaluation: now + month,
    start_time_feedback: @assessment[:product_assessment] ? Assessment.product_feedback_start(now + month) : now + month,
    end_time_feedback: now + 2 * month
  )

  haml "assessments/prepare_duplicate".to_sym, escape_html: false
end

post '/assessment/:id/duplicate' do |id|
  halt 403 unless auth_to('assessment_admin')
  @user=User[session["user_id"]]
  original_assessment_id=params['origin_id']
  @assessment=Assessment[original_assessment_id]
  raise Coeval::NoAssessmentIdError, original_assessment_id unless @assessment
  halt 403 if @assessment[:product_assessment] && !can_manage_course_assessments?(@assessment.course)
  halt 403 if course_assistant_for_assessment?(@assessment, session['user_id'])

  orders = assessment_criterion_orders
  datetime_values=assessment_datetime_values(params)
  halt_invalid_assessment_datetime_order(datetime_values)
  # Primero, genero el archivo de copia
  new_assessment_id=nil
  $db.transaction(:rollback=>:reraise) do

    @new_assessment=Assessment.create(
      **@assessment.values.slice(*Coeval::GroupProducts::WEIGHT_COLUMNS.values),
      product_assessment: @assessment[:product_assessment],
      product_voter_count: @assessment[:product_voter_count],
      product_delivery_mode: @assessment[:product_delivery_mode],
      product_self_evaluation: @assessment[:product_self_evaluation],
      name:params["name"].strip,
      course_id:@assessment[:course_id],
      description:params["description"],
      active:!params["active"].nil?,
      grade_system: params['grade_system'].strip,
      grade_parameter_1: params['grade_parameter_1']=="" ? nil : params['grade_parameter_1'],
      grade_parameter_2: params['grade_parameter_2']=="" ? nil : params['grade_parameter_2'],
      **datetime_values
    )
    new_assessment_id=@new_assessment[:id]
    @new_assessment.update_criteria(orders, replace: true) unless orders.empty?

    @assessment.teams.each do |team|
      team_id=team[:id]
      if !params['team_active'].nil? and params['team_active'][team_id.to_s]
        team.copy_to_assessment(new_assessment_id, name: params['team_name'][team_id.to_s])
      end
    end
  end
  if new_assessment_id
    add_message(::I18n::t(:Correct_assessment_duplicate))

    redirect url("/assessment/#{new_assessment_id}")
  else
    add_message(::I18n::t(:Incorrect_assessment_duplicate))
    redirect url("/assessment/#{original_assessment_id}")
  end

end


post '/assessment/:id/edit' do |id|
  halt 403 unless auth_to('assessment_admin')
  @user=User[session["user_id"]]
  @assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless @assessment
  halt 403 if @assessment[:product_assessment] && !can_manage_course_assessments?(@assessment.course)
  halt 403 if course_assistant_for_assessment?(@assessment, session['user_id'])

  datetime_values=assessment_datetime_values(params)
  halt_invalid_assessment_datetime_order(datetime_values)

  orders = assessment_criterion_orders
  replace_criteria = params['replace_criteria'] == '1'
  product_options = if @assessment[:product_assessment]
                      group_product_weight_options.merge(group_product_delivery_options)
                    else
                      {}
                    end
  $db.transaction do
    @assessment.lock!
    if replace_criteria || !orders.empty?
      halt 409, t(:Product_assessment_criteria_locked) if @assessment.product_criteria_locked?
      @assessment.update_criteria(orders, replace: replace_criteria)
    end

    if params["name"].length>0
      @assessment.update(name:params["name"].strip,
                         description:params["description"],
                         active:!params["active"].nil?,
                         grade_system: params['grade_system'].strip,
                         grade_parameter_1: params['grade_parameter_1']=="" ? nil : params['grade_parameter_1'],
                         grade_parameter_2: params['grade_parameter_2']=="" ? nil : params['grade_parameter_2'],
                         **datetime_values
                         )
    end

    @assessment.update(product_options) unless product_options.empty?
  end

  haml "assessments/edit".to_sym, escape_html: false
end


get '/assessment/:id/check_open_ended_responses' do |id|
  @user=User[session["user_id"]]
  @assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless @assessment
  assistant_team_ids=assistant_visible_team_ids_for(@assessment, session['user_id'])
  course_assistant=course_assistant_for_assessment?(@assessment, session['user_id'])
  halt 403 unless (auth_to('assessment_admin') && !course_assistant) || (auth_to('assessment_view') && assistant_team_ids.any?)

  @open_ended=@assessment.open_ended_responses
  @open_ended=@open_ended.where(team_id:assistant_team_ids) if course_assistant || !auth_to('assessment_admin')
  @open_ended=@open_ended.order_by(:team_id, :criterion_id, :student_from, :student_to)
  #@gs=Coeval::GradingSystem.new(@assessment)
  haml "assessments/check_open_ended_responses".to_sym, escape_html: false
end

post '/assessment/:id/check_open_ended_responses' do |id|
  @user=User[session["user_id"]]
  @assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless @assessment
  assistant_team_ids=assistant_visible_team_ids_for(@assessment, session['user_id'])
  course_assistant=course_assistant_for_assessment?(@assessment, session['user_id'])
  halt 403 unless (auth_to('assessment_admin') && !course_assistant) || (auth_to('assessment_view') && assistant_team_ids.any?)
  allowed_response_ids=nil
  if course_assistant || !auth_to('assessment_admin')
    allowed_response_ids=@assessment.open_ended_responses.where(team_id:assistant_team_ids).map(:ass_id)
  end
  @result=Result.new
  params.fetch("response_total", {}).each_pair do |criterion, values_total|
    values_total=values_total.select {|response_id| allowed_response_ids.include?(response_id.to_i)} if allowed_response_ids
    values_to_omit=[]
    if params['response'] and params['response'][criterion]
      values_to_omit=params['response'][criterion].keys
    end
    values_to_omit=values_to_omit.select {|response_id| allowed_response_ids.include?(response_id.to_i)} if allowed_response_ids
    values_to_maintain=values_total-values_to_omit
      $db.transaction do
        if values_to_maintain.length>0
          AssessmentResponse.where(criterion_id: criterion,
                                   student_assessment_id:values_to_maintain).update(omitted:false)
          @result.success("Se presentan #{values_to_maintain.length} del criterio #{criterion}")

        end
        if values_to_omit.length>0
          AssessmentResponse.where(criterion_id: criterion, student_assessment_id:values_to_omit).update(omitted:true)
          @result.success("Se omiten #{values_to_omit.length} del criterio #{criterion}")
        end
      end
  end
  add_result(@result)
  @open_ended=@assessment.open_ended_responses
  @open_ended=@open_ended.where(team_id:assistant_team_ids) if course_assistant || !auth_to('assessment_admin')
  @open_ended=@open_ended.order_by(:team_id, :criterion_id, :student_from, :student_to)
  haml "assessments/check_open_ended_responses".to_sym, escape_html: false
end



get '/assessment/:id/from/:student_from/to/:student_to' do |id, student_from_id, student_to_id|
  @assessment=Assessment[id]
  raise Coeval::NoAssessmentIdError, id if !@assessment
  halt 404 if @assessment[:product_assessment]
  if params['preview'] == '1'
    @preview_student = student_for_assessment_preview(@assessment, student_from_id)
    headers 'Cache-Control' => 'private, no-store'
    halt 403 unless @preview_student[:active] && @assessment[:active] && @assessment.course[:active] &&
      @preview_student.authorizations.any? { |authorization| authorization.id == 'assessment_evaluate' }
  else
    halt 403 unless auth_to('assessment_evaluate') && is_session_user(student_from_id)
  end
  halt 403 unless @assessment.evaluation_moment?
  @student_from=User[student_from_id]
  raise Coeval::NoUserIdError, student_from_id if !@student_from
  @student_to=User[student_to_id]
  raise Coeval::NoUserIdError, student_to_id if !@student_to

  @cem=Coeval::CoevaluationManager.new(@assessment, @student_from, @student_to)
  unless @cem.valid?(persist: false)
    halt 404 if @preview_student
    add_message(@cem.result.message)
    redirect back
  end

  #$log.info(@cem.student_criteria)


  haml "assessments/evaluate_from_to".to_sym, escape_html: false
end

post '/assessment/receive_response' do
  $log.info(params)
  halt 403 unless (auth_to('assessment_evaluate'))
  @assessment=Assessment[params["assessment_id"]]
  raise Coeval::NoAssessmentIdError, params["assessment_id"] if !@assessment
  halt 404 if @assessment[:product_assessment]
  halt 403 unless @assessment.evaluation_moment?
  @student_from=User[params["student_from"]]
  raise Coeval::NoUserIdError, params["student_from"] if !@student_from
  @student_to=User[params["student_to"]]
  raise Coeval::NoUserIdError, params["student_to"] if !@student_to

  if not is_session_user(@student_from[:id])
    halt 403
  end

  incomplete = $db.transaction do
    @assessment.lock!
    halt 403 unless @assessment.evaluation_moment?
    @cem = Coeval::CoevaluationManager.new(@assessment, @student_from, @student_to)
    unless @cem.valid?
      add_result(@cem.result)
      redirect back
    end

    if @cem.student_assessment[:complete]
      add_message(t(:Assessment_already_complete), :warning)
      redirect back
    end

    @cem.update_assessment(params)
    params['save_and_submit'] && !@cem.validate_complete_assessment
  end

  add_result(@cem.result)
  if incomplete
    redirect url("/assessment/#{@assessment.id}/from/#{@student_from.id}/to/#{@student_to.id}")
  end
  redirect url("/assessment/#{@assessment.id}")

end



# @!endgroup

# Only the course lead with management permission or a system administrator.
def can_manage_assessment_schedule?(assessment)
  user = User[session['user_id']]
  Coeval::ControllersPermits.can_manage_assessment_schedule?(assessment, user, authorized: method(:auth_to))
end

post '/assessment/:id/schedule/:action' do |id, action|
  assessment = Assessment[id]
  raise Coeval::NoAssessmentIdError, id unless assessment
  halt 403 unless can_manage_assessment_schedule?(assessment)
  halt 404 unless %w[open_evaluation close_evaluation open_feedback close_feedback].include?(action)

  now = Time.now
  week = 7 * 24 * 60 * 60
  values = case action
           when 'open_evaluation'
             changes = {start_time_evaluation: now - 60 * 60, end_time_evaluation: now + week}
             [:start_time_feedback, :end_time_feedback].each do |field|
               changes[field] = assessment[field] + week unless assessment[field].nil?
             end
             if changes[:start_time_feedback] || assessment.separate_product_deadlines?
               earliest = changes[:end_time_evaluation]
               earliest = Assessment.product_feedback_start(earliest) if assessment[:product_assessment]
               changes[:start_time_feedback] = [changes[:start_time_feedback], earliest].compact.max
             end
             if changes[:end_time_feedback]
               feedback_start = changes[:start_time_feedback] || changes[:end_time_evaluation]
               if changes[:end_time_feedback] <= feedback_start
                 changes[:end_time_feedback] = feedback_start + week
               end
             end
             changes
           when 'close_evaluation'
             {end_time_evaluation: [assessment[:end_time_evaluation], now].compact.min}
           when 'open_feedback'
             {end_time_evaluation: now, start_time_feedback: now, end_time_feedback: now + week}
           when 'close_feedback'
             {end_time_feedback: now}
           end
  if assessment.separate_product_deadlines? && values.key?(:end_time_evaluation)
    values[:end_time_staff_evaluation] = action == 'open_evaluation' ? now + week : [assessment[:end_time_staff_evaluation], now].min
    values[:end_time_evaluation] = [assessment[:end_time_evaluation], now].min if action == 'open_feedback'
  end
  halt_invalid_assessment_datetime_order(assessment.values.merge(values))
  assessment.update(values)
  add_message(t(:Assessment_schedule_updated))
  redirect url("/assessment/#{assessment[:id]}")
end

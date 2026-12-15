require 'sequel'
require_relative 'models'
class Assessment < Sequel::Model
  def self.product_feedback_start(*deadlines)
    last_close = deadlines.compact.max
    last_close + 60 if last_close
  end

  def course
    Course[self[:course_id]]
  end
  def local_datetime(field)
    Coeval::TimeZone.local(self[field] || Time.now, course.timezone)
  end

  def formatted_datetime(field)
    self[field].nil? ? '--' : "#{local_datetime(field).strftime('%Y-%m-%d %H:%M %:z')} (#{course.timezone})"
  end

  def course_name
    course[:name]
  end

  def delete_complete
    # First, get teams and students
    teams_id=teams.map {|team| team[:id]}
    students_id=StudentTeam.where(team_id: teams_id).map {|st| st[:student_id]}
    sta=StudentAssessment.where(team_id: teams_id)
    AssessmentResponse.where(student_assessment_id:sta.map {|stai|stai[:student_assessment_id]}).delete
    AssessmentCriterion.where(assessment_id:self[:id]).delete
    sta.delete
    StudentAssessment.where(team_id: teams_id).delete
    StudentTeam.where(team_id: teams_id).delete
    Team.where(id:teams_id).delete
    self.delete
    return true


  end
  def student_assessments
    StudentAssessment.where(team_id: teams.map {|team| team[:id]})
  end
  def criteria_hash
    AssessmentCriterion.where(assessment_id: id).to_hash(:criterion_id, :criterion_order)
  end

  def product_criteria_locked?
    self[:product_assessment] && !$db[:group_product_reviews].where(team_id: teams.select(:id)).empty?
  end

  def criteria_with_responses
    if self[:product_assessment]
      team_ids = teams.select(:id)
      review_ids = $db[:group_product_reviews].where(team_id: team_ids).select(:id)
      group_ids = GroupProductResponse.where(review_id: review_ids).distinct.select_map(:criterion_id)
      external_ids = ExternalProductResponse.where(review_id: review_ids).distinct.select_map(:criterion_id)
      return group_ids | external_ids
    end

    AssessmentResponse.where(student_assessment_id: student_assessments.select(:id))
      .distinct.select_map(:criterion_id)
  end

  # The caller locks this assessment while changing its criteria.
  def update_criteria(orders, replace:)
    assignments = AssessmentCriterion.where(assessment_id: id)
    removed_ids = orders.select { |_, order| order.nil? }.keys
    removed_ids |= assignments.select_map(:criterion_id) - orders.keys if replace
    removable_ids = removed_ids - criteria_with_responses
    assignments.where(criterion_id: removable_ids).delete unless removable_ids.empty?

    orders.each do |criterion_id, order|
      next if order.nil?

      assignment = assignments.first(criterion_id: criterion_id) ||
        AssessmentCriterion.new(assessment_id: id, criterion_id: criterion_id)
      assignment.set(criterion_order: order).save_changes
    end
  end

  def teacher
    User[course[:teacher_id]]
  end
  def teams
    Team.where(:assessment_id=>self[:id])
  end
  def separate_product_deadlines?
    self[:product_assessment] && self[:separate_product_deadlines]
  end

  def schedule_fields(fields)
    return fields unless separate_product_deadlines?
    fields.flat_map { |field| field == :end_time_evaluation ? [field, :end_time_staff_evaluation] : field }
  end

  def schedule_label(field)
    separate_product_deadlines? && field == :end_time_evaluation ? :student_evaluation_end : field
  end

  def any_evaluation_open?
    evaluation_moment? || evaluation_moment?(staff: true)
  end

  def evaluation_moment?(now = Time.now, staff: false)
    deadline = staff && separate_product_deadlines? ? :end_time_staff_evaluation : :end_time_evaluation
    correct_start=self[:start_time_evaluation].nil? || self[:start_time_evaluation]<=now
    correct_end=self[deadline].nil? || self[deadline]>now
    correct_start and correct_end
  end

  def feedback_moment?(now = Time.now)
    correct_start=self[:start_time_feedback].nil? || self[:start_time_feedback]<=now
    correct_end=self[:end_time_feedback].nil? || self[:end_time_feedback]>=now

    correct_start and correct_end
  end


  def periods_ended?(now = Time.now)
    evaluation_end = self[:end_time_evaluation]
    feedback_end = self[:end_time_feedback]
    evaluation_end && feedback_end && evaluation_end <= now && feedback_end < now
  end


  def open_ended_responses(extra_criteria= { })

    where_cond={criterion_type:'open_ended', assessment_id:self[:id]}.merge(extra_criteria)

    $db[:assessments_results_raw].where(where_cond)
  end

  def response_detail_student
    $db["SELECT MAX(team_id) as team_id, student_id, SUM(n_responses) AS n_responses_total,
AVG(perc_complete) as avg_perc_complete,
AVG(response_avg_partial) AS response_avg_partial_total,
AVG(response_avg) AS response_avg_total

 FROM (SELECT student_to as student_id, team_id, criterion_id, COUNT(DISTINCT(student_from)) as n_students,
COUNT(DISTINCT(ass_id)) as n_responses,
AVG(CASE WHEN saved = 1 THEN 1 ELSE 0 END)*100 AS perc_complete,
AVG(response_value-min_points)/(max_points-min_points) AS response_avg_partial,
AVG(CASE
        WHEN response_value IS NULL THEN 0
        ELSE (response_value-min_points)/(max_points-min_points)
    END) AS response_avg

FROM assessments_results_raw
WHERE assessment_id=? AND criterion_type!='open_ended' GROUP BY team_id, student_to, criterion_id
ORDER BY student_to, criterion_id) AS t GROUP BY student_id ", self[:id]]
  end


  # For each team, retrieve the completion rate of their members
  def teams_completation_rate
    $db["SELECT
  t.id AS team_id,
  t.name AS team_name,
  u.name AS teacher_name,
  COUNT(DISTINCT arr.student_from) AS n_students,
  COUNT(DISTINCT arr.ass_id) AS n_responses,
  AVG(CASE
        WHEN arr.student_from IS NULL THEN NULL
        WHEN arr.saved = 1 THEN 1.0
        ELSE 0.0
      END) * 100 AS perc_complete,
  AVG(CASE
        WHEN arr.criterion_type = 'open_ended' THEN NULL
        ELSE (arr.response_value - arr.min_points) / (arr.max_points - arr.min_points)
      END) AS response_avg_partial,
  AVG(CASE
        WHEN arr.ass_id IS NULL OR arr.criterion_type = 'open_ended' THEN NULL
        WHEN arr.response_value IS NULL THEN 0
        ELSE (arr.response_value - arr.min_points) / (arr.max_points - arr.min_points)
      END) AS response_avg
FROM teams t
INNER JOIN users u ON u.id = t.teacher_id
LEFT JOIN assessments_results_raw arr ON arr.team_id = t.id
WHERE t.assessment_id = ?
GROUP BY t.id, t.name, u.name
ORDER BY t.name", self[:id]].to_hash(:team_id)



  end
  # Retrieves the list of other students of a team
  # of a given student
  def are_student_from_same_team?(student_from, student_to)
    res=$db['SELECT count(DISTINCT(student_id)) as st_n,
COUNT(DISTINCT(team_id)) as t_n
FROM student_teams st INNER JOIN teams t ON st.team_id=t.id
WHERE student_id IN (?,?) and assessment_id=?', student_from[:id],
        student_to[:id], self[:id]].first
    res[:t_n]==1 and ((student_from[:id]==student_to[:id] and res[:st_n]==1 ) or
      (student_from[:id]!=student_to[:id] and res[:st_n]==2))
  end

  def complete_report

  end


  # Retrieves the complete structure of criteria
  # and levels
  # To maintain order, I will retrieve as an array
  def criteria_structure
    out=$db["SELECT criterion_order, c.name as criterion_name,
c.criterion_type as criterion_type, ac.criterion_id, points, description as level_description FROM criteria c INNER JOIN
 assessment_criteria ac ON ac.criterion_id=c.id
LEFT JOIN criterion_levels cl ON ac.criterion_id=cl.criterion_id
WHERE assessment_id=? ORDER BY criterion_order, ac.criterion_id, points DESC", self[:id]].all
    out.group_by { |row| row[:criterion_id] }.values.map do |rows|
      first = rows.first
      levels = rows.filter_map do |row|
        { points: row[:points], description: row[:level_description] } unless row[:points].nil?
      end
      {
        criterion_order: first[:criterion_order],
        criterion_id: first[:criterion_id],
        criterion_name: first[:criterion_name],
        criterion_type: first[:criterion_type],
        levels: levels
      }
    end
  end



end

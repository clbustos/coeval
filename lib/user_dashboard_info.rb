# Copyright (c) 2016-2023, Claudio Bustos Navarrete
# All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions are met:
#
# * Redistributions of source code must retain the above copyright notice, this
#   list of conditions and the following disclaimer.
#
# * Redistributions in binary form must reproduce the above copyright notice,
#   this list of conditions and the following disclaimer in the documentation
#   and/or other materials provided with the distribution.
#
# * Neither the name of the copyright holder nor the names of its
#   contributors may be used to endorse or promote products derived from
#   this software without specific prior written permission.
#
# THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
# AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
# IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
# DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
# FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
# DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
# SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
# CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
# OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
# OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

# Provides information to user dashboard
class UserDashboardInfo
  attr_reader :user
  def initialize(user)
    @user=user
    #@sr_active=user.systematic_reviews.where(:active=>true)
  end
  def is_administrator_assessment?(assessment)
    raise Coeval::NoAssessmentIdError, nil unless assessment
    assessment.teacher[:id]==self.user[:id]
  end
  def is_evaluation_complete?(assessment, team_id: nil)
    responses = $db[:assessments_results_raw].where(assessment_id: assessment.id, student_to: @user.id)
    responses = responses.where(team_id: team_id) if team_id
    res = responses.select(Sequel.function(:sum, :saved).as(:guardados), Sequel.function(:count, Sequel.lit('*')).as(:n)).first
    res[:guardados]==res[:n]
  end

  def student_dashboard?
    user[:role_id] == 'student' && user[:active]
  end

  def active_peer_assessments(now = Time.now)
    assessments = user.assessments.where(product_assessment: false, active: true)
    return assessments.all unless user[:role_id] == 'student'
    return [] unless student_dashboard?

    open_assessments(assessments.where(course_id: active_course_ids), now)
  end

  def active_product_assessments(now = Time.now)
    return [] unless user[:active]

    assessments = product_assessments.where(active: true, course_id: active_course_ids).order(:name)
    student_dashboard? ? open_assessments(assessments, now) : assessments.all
  end

  def product_task_status(assessment)
    products = Coeval::GroupProducts.new(assessment)
    own_teams = if StudentCourse[course_id: assessment[:course_id], student_id: user[:id]] &&
                   user.authorizations.any? { |authorization| authorization.id == 'assessment_evaluate' }
                  products.teams_for(user[:id])
                else
                  []
                end

    staff_targets = products.staff_team_ids(user[:id])
    external_targets = products.external_team_ids(user[:id])
    peer_targets = own_teams.empty? ? [] : products.targets_for(own_teams) - staff_targets - external_targets
    self_targets = peer_targets & own_teams
    independent_targets = (staff_targets | external_targets) - self_targets
    other_targets = (peer_targets - self_targets) - independent_targets
    review_targets = independent_targets | peer_targets
    submissions = products.product_metadata
    submitted_teams = submissions.keys
    reviewed_teams = products.reviews.where(reviewer_id: user[:id]).select_map(:team_id)
    open = assessment[:active] && assessment.course[:active] && assessment.evaluation_moment?
    staff_open = assessment[:active] && assessment.course[:active] && assessment.evaluation_moment?(staff: true)
    voting_open = open && products.all_products_submitted?(submitted_teams)
    completed_targets = peer_targets.empty? ? {} : products.targets_meeting_vote_minimum(own_teams)
    minimum_met_ids = peer_targets.select do |team_id|
      source_id = self_targets.include?(team_id) ? team_id : own_teams.first
      completed_targets.fetch(source_id).include?(team_id)
    end
    {
      show_delivery: own_teams.any?,
      evaluation_open: open,
      delivered: (own_teams - submitted_teams).empty?,
      own_submissions: submissions.slice(*own_teams).values,
      show_self_evaluation: self_targets.any?,
      can_self_evaluate: voting_open,
      self_evaluated: (self_targets - reviewed_teams).empty?,
      show_review: other_targets.any?,
      can_review: voting_open,
      review_teams: products.teams.select { |team_id, _| review_targets.include?(team_id) },
      reviewed_team_ids: reviewed_teams,
      minimum_met_ids: minimum_met_ids,
      self_review_team_ids: self_targets,
      evaluation_available: (open && (own_teams.any? || peer_targets.any?)) || (staff_open && independent_targets.any?),
      waiting_review_team_ids: (voting_open ? [] : peer_targets) | (staff_open ? [] : independent_targets),
      product_titles: submissions.transform_values { |product| product[:title] },
      reviewed: (other_targets - reviewed_teams).empty?,
      waiting_for_deliveries: open && !voting_open && peer_targets.any?
    }
  end

  def past_assessments(now = Time.now)
    return [] unless student_dashboard?

    peer_assessments = user.assessments.where(product_assessment: false).all
    (peer_assessments + product_assessments.all)
      .select { |assessment| assessment.periods_ended?(now) }
      .sort_by { |assessment| [-[assessment[:end_time_feedback], assessment[:end_time_evaluation]].max.to_f, assessment[:id]] }
  end

  def active_teacher_courses
    if @user[:role_id]=='administrator'
      return Course.where(active:true).order(:name).all.map do |course|
        {course:course, role: :Administrator}
      end
    end

    lead_courses=Course.where(teacher_id:@user[:id], active:true).all.map do |course|
      {course:course, role: :Lead_teacher}
    end

    assistant_course_ids=AssistantTeacher.where(teacher_id:@user[:id]).map(:course_id)
    assistant_courses=Course.where(id:assistant_course_ids, active:true).all.map do |course|
      {course:course, role: :Assistant_teacher}
    end

    (lead_courses + assistant_courses)
      .uniq {|course_data| course_data[:course][:id]}
      .sort_by {|course_data| course_data[:course][:name].to_s.downcase}
  end


  def quantitative_assessment(assessment, type, team_id: nil)
    raise Coeval::NoAssessmentIdError, nil unless assessment

    team_id ||= Team.team_id_of_student_assessment(user.id, assessment.id)
    team_o=Team[team_id]
    return nil unless team_o
    rp=team_o.response_pivot(type)

    student_pivot=rp.pivot[self.user[:id]]
    return nil unless student_pivot

    criteria_names=rp.criteria.inject({}) do |ac, criterion|
      ac[criterion[:criterion_id]]=criterion[:criterion_name]
      ac
    end
    named_pivot=student_pivot.inject({}) do |ac, criterion_data|
      criterion_id, value=criterion_data
      ac[criteria_names.fetch(criterion_id, criterion_id)]=value
      ac
    end

    named_pivot.merge(total: rp.calculate_student_total[self.user[:id]])
  end
  def qualitative_assessment(assessment, team_id: nil)
    raise Coeval::NoAssessmentIdError, nil unless assessment

    responses = assessment.open_ended_responses(student_to: user.id)
    team_id ? responses.where(team_id: team_id) : responses
  end

  def is_member?(assessment)
    raise Exception("TODO")
  end
  def get_users_to_assess(assessment)
    raise Coeval::NoAssessmentIdError, nil unless assessment

    team_id=Team.team_id_of_student_assessment( self.user[:id],assessment[:id])
    students_team=StudentTeam.where(team_id:team_id).map {|v| v[:student_id]}
    students_to=User.where(:id=>students_team).to_hash(:id, :name)
    student_assessments=StudentAssessment.where(:team_id=>team_id, :student_from=>self.user[:id]).to_hash(:student_to)
    #$log.info(student_assessments)

    out=students_to.inject({}) do |ac,v|
      student_id=v[0]
      student_name=v[1]
      sa_local=student_assessments.fetch(student_id,{:saved=>false,:complete=>false, :sent=>nil})

      ac[student_id]={name:student_name,
                      saved: sa_local[:saved],
                      complete: sa_local[:complete],
                      sent: sa_local[:sent]
      }
      ac
    end

    out
  end

  private

  def active_course_ids
    Course.where(active: true).select(:id)
  end

  def open_assessments(assessments, now)
    assessments.all.select do |assessment|
      assessment.evaluation_moment?(now) || assessment.feedback_moment?(now)
    end
  end

  def product_assessments
    invitation_ids = $db[:external_evaluator_invitations].where(user_id: user[:id]).select(:id)
    external_team_ids = $db[:external_product_assignments].where(invitation_id: invitation_ids).select(:team_id)
    staff_course_ids = Course.where(teacher_id: user[:id])
      .or(id: AssistantTeacher.where(teacher_id: user[:id]).select(:course_id)).select(:id)
    teams = Team.where(id: external_team_ids).or(teacher_id: user[:id])
    if user.authorizations.any? { |authorization| authorization.id == 'assessment_evaluate' }
      own_team_ids = StudentTeam.where(student_id: user[:id]).select(:team_id)
      own_assessment_ids = Assessment.where(course_id: user.courses.select(:id)).select(:id)
      teams = teams.or(id: own_team_ids, assessment_id: own_assessment_ids)
    end
    Assessment.where(product_assessment: true)
      .where(Sequel.|({id: teams.select(:assessment_id)}, {course_id: staff_course_ids}))
  end
end

module Coeval
  class ControllersPermits
    def self.staff_product_overview?(course, user, course_assistant:)
      course[:teacher_id] == user.id || course_assistant
    end

    def self.can_manage_course_assessments?(course, user, authorized:)
      user && user[:active] && (user[:role_id] == 'administrator' ||
        (user.id == course[:teacher_id] && authorized.call('assessment_admin')))
    end

    def self.can_manage_assessment_schedule?(assessment, user, authorized:)
      user && (user[:role_id] == 'administrator' ||
        (authorized.call('course_admin') && assessment.course[:teacher_id] == user[:id]))
    end

    def self.can_edit_assessment?(assessment_admin:, course_assistant:, product_assessment:, product_manager:)
      assessment_admin && !course_assistant && (!product_assessment || product_manager)
    end

    def self.can_manage_course?(course_admin:, course_assistant:)
      course_admin && !course_assistant
    end

    def self.can_manage_assessments_on_course_page?(assessment_admin:, course_assistant:)
      assessment_admin && !course_assistant
    end

    def self.assistant_can_monitor_course?(course_assistant:, authorized:)
      course_assistant && authorized.call('course_assistant_monitor')
    end

    def self.assistant_visible_team_ids_for(assessment, user_id, eligible:, authorized:)
      return [] unless eligible
      return assessment.teams.map(:id) if authorized.call('course_assistant_monitor')

      assessment.teams.where(teacher_id: user_id).map(:id)
    end

    def self.can_preview_team_students?(team, course_manager:)
      course_manager || (!team.assessment[:product_assessment] && yield.include?(team.id))
    end

    def self.can_remove_team_student?(course_manager:, team_id:, locked_team_ids:)
      course_manager && team_id && !locked_team_ids.include?(team_id)
    end

    def self.can_remove_course_student?(course_manager:, student_id:, locked_student_ids:)
      course_manager && !locked_student_ids.include?(student_id)
    end

    def self.can_edit_profile_field?(field, user_admin:, own_profile:)
      case field
      when :role, :active
        user_admin && !own_profile
      when :language
        user_admin || own_profile
      when :login, :name, :email
        user_admin
      end
    end
  end
end

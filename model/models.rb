require 'sequel'
require_relative 'group'
require_relative 'user'
#require_relative 'messages'

Sequel.inflections do |inflect|
  inflect.irregular 'criterion','criteria'
end


class Criterion < Sequel::Model
  self.unrestrict_primary_key

  TYPES = %w[ordered_levels open_ended].freeze
  RESERVED_IDS = %w[assessment_id student_from student_to save save_and_submit].freeze

  def self.valid_identifier?(id)
    id.match?(/\A[\p{L}\p{N}][\p{L}\p{N}_-]{0,49}\z/) &&
      id.each_codepoint.all? { |codepoint| codepoint <= 0xFFFF } &&
      !RESERVED_IDS.include?(id)
  end

  def self.has_responses?(conditions)
    [AssessmentResponse, GroupProductResponse, ExternalProductResponse].any? do |model|
      model.where(conditions).any?
    end
  end
end

class CriterionLevel < Sequel::Model
  self.unrestrict_primary_key

  def self.parse_points(value)
    return unless value.match?(/\A[+-]?[0-9]+\z/)

    points = Integer(value, 10, exception: false)
    points if (-2_147_483_648..2_147_483_647).cover?(points)
  end
end


class User < Sequel::Model

end


class StudentCourse < Sequel::Model
  self.unrestrict_primary_key

end
class Institution < Sequel::Model

end
class Group < Sequel::Model

end

class AssessmentCriterion < Sequel::Model
  self.unrestrict_primary_key
end


class StudentAssessment < Sequel::Model

end

class AssessmentResponse < Sequel::Model
  self.unrestrict_primary_key
end

class StudentTeam < Sequel::Model
  self.unrestrict_primary_key
end

class AssistantTeacher < Sequel::Model
  self.unrestrict_primary_key
end

class GroupProductResponse < Sequel::Model
  set_dataset :group_product_responses
end

class ExternalProductResponse < Sequel::Model
  set_dataset :external_product_responses
end

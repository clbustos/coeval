require 'uri'
require 'bigdecimal'

module Coeval
  class GroupProducts
    WEIGHT_COLUMNS = {
      student: :product_student_weight,
      teacher: :product_teacher_weight,
      external: :product_external_weight
    }.freeze
    DEFAULT_WEIGHTS = { student: 100, teacher: 0, external: 0 }.freeze

    DELIVERY_MODES = %w[both file link].freeze

    MAX_UPLOAD_BYTES = 25 * 1024 * 1024

    attr_reader :teams

    def initialize(assessment)
      @assessment = assessment
      @teams = assessment.teams.order(:name, :id).to_hash(:id)
    end

    def teams_for(user_id)
      StudentTeam.where(team_id: @teams.keys, student_id: user_id).map(:team_id)
    end

    def targets_for(source_ids)
      @assessment[:product_self_evaluation] ? @teams.keys : @teams.keys - source_ids
    end

    def external_team_ids(user_id)
      invitations = $db[:external_evaluator_invitations].where(course_id: @assessment[:course_id], user_id: user_id)
      external_assignments.where(invitation_id: invitations.select(:id)).select_map(:team_id)
    end

    def external_invitations
      $db[:external_evaluator_invitations].where(course_id: @assessment[:course_id]).exclude(user_id: nil)
    end

    def external_assignments
      $db[:external_product_assignments].where(team_id: teams.keys)
    end

    def completed_external_teams
      reviews.where(source_team_id: nil, staff_review: false).select_hash_groups(:reviewer_id, :team_id)
    end

    def staff_team_ids(user_id)
      course_id = @assessment[:course_id]
      if @assessment.course[:teacher_id] == user_id ||
          AssistantTeacher[course_id: course_id, teacher_id: user_id]
        return teams.keys
      end

      teams.values.select { |team| team[:teacher_id] == user_id }.map(&:id)
    end

    def self.youtube_video_id(link)
      uri = URI.parse(link.to_s)
      return unless uri.is_a?(URI::HTTP)

      video_id = case uri.host&.downcase
                 when 'youtu.be'
                   uri.path.delete_prefix('/')
                 when 'youtube.com', 'www.youtube.com', 'm.youtube.com'
                   if uri.path == '/watch'
                     URI.decode_www_form(uri.query.to_s).assoc('v')&.last
                   else
                     uri.path.match(%r{\A/(?:shorts|live|embed)/([^/]+)/?\z})&.[](1)
                   end
                 end
      video_id if video_id&.match?(/\A[A-Za-z0-9_-]{11}\z/)
    rescue URI::InvalidURIError, ArgumentError
      nil
    end

    def accepts_files?
      @assessment[:product_delivery_mode] != 'link'
    end

    def accepts_links?
      @assessment[:product_delivery_mode] != 'file'
    end

    def products
      $db[:group_products].where(team_id: @teams.keys)
    end

    def product_metadata
      products.select(:team_id, :title, :external_url, :filename, :submitted_at).to_hash(:team_id)
    end

    def all_products_submitted?(submitted_team_ids = products.select_map(:team_id))
      (teams.keys - submitted_team_ids).empty?
    end

    def reviews
      $db[:group_product_reviews].where(team_id: @teams.keys)
    end

    def self.weights(assessment)
      WEIGHT_COLUMNS.to_h do |role, column|
        [role, assessment ? assessment[column] : DEFAULT_WEIGHTS.fetch(role)]
      end
    end

    def weighted_scores(criteria, reviews, responses)
      criterion_role_averages(criteria, reviews, responses).to_h do |criterion, averages|
        [criterion[:criterion_id], weighted_average(averages)]
      end
    end

    def team_result(criteria, reviews, responses)
      normalized_averages = criterion_role_averages(criteria, reviews, responses).map do |criterion, averages|
        averages.transform_values { |average| normalized_score(criterion, average) }
      end

      by_role = WEIGHT_COLUMNS.keys.to_h do |role|
        [role, complete_average(normalized_averages.map { |averages| averages[role] })]
      end
      [by_role, weighted_average(by_role)]
    end

    def criterion_grade(criterion, score)
      grade_for(normalized_score(criterion, score))
    end

    def grade_for(proportion)
      return unless proportion && @assessment[:grade_system] == 'chilean' &&
        @assessment[:grade_parameter_1]&.between?(1, 99)

      Coeval::GradingSystem.new(@assessment).grade(proportion)
    end

    def normalized_score(criterion, score)
      min, max = criterion[:levels].map { |level| level[:points] }.minmax
      return unless score && min && max

      max == min ? 1.to_r : (score - min) / (max - min)
    end
    private :normalized_score

    def review_role(review)
      return :teacher if review[:staff_review]

      review[:source_team_id] ? :student : :external
    end
    private :review_role

    def student_feedback(team_id, criteria, reviews, responses)
      groups = reviews.group_by do |review|
        role = review_role(review)
        role == :student && review[:source_team_id] == team_id ? :self : role
      end
      roles = WEIGHT_COLUMNS.keys
      roles << :self if groups.key?(:self)
      roles.to_h do |role|
        entries = groups.fetch(role, [])
        values = criteria.to_h do |criterion|
          id = criterion[:criterion_id]
          answers = entries.filter_map { |review| responses.fetch(review[:id], {})[id] }
          value = if criterion[:criterion_type] == 'open_ended'
                    answers.reject { |answer| answer.strip.empty? }.shuffle
                  else
                    complete_average(answers.filter_map { |answer| CriterionLevel.parse_points(answer) })
                  end
          [id, value]
        end
        [role, values]
      end
    end

    def criterion_role_averages(criteria, reviews, responses)
      reviews_by_role = reviews.group_by { |review| review_role(review) }

      criteria.reject { |criterion| criterion[:criterion_type] == 'open_ended' }.to_h do |criterion|
        averages = WEIGHT_COLUMNS.keys.to_h do |role|
          scores = reviews_by_role.fetch(role, []).filter_map do |review|
            value = responses.fetch(review[:id], {})[criterion[:criterion_id]]
            CriterionLevel.parse_points(value) if value
          end
          [role, complete_average(scores)]
        end
        [criterion, averages]
      end
    end
    private :criterion_role_averages

    def complete_average(values)
      values.sum.to_r / values.size unless values.empty? || values.any?(&:nil?)
    end
    private :complete_average

    def weighted_average(averages)
      weights = self.class.weights(@assessment).select { |_, weight| weight.positive? }
      return unless weights.any? && weights.keys.all? { |role| averages[role] }

      weights.sum { |role, weight| averages.fetch(role) * weight.to_r / 100 }
    end
    private :weighted_average

    def student_reviews(team_id, student_id)
      reviews.where(source_team_id: team_id, reviewer_id: student_id, staff_review: false)
    end

    def response_values(review_ids)
      [GroupProductResponse, ExternalProductResponse].flat_map do |model|
        model.where(review_id: review_ids).all
      end.group_by(&:review_id).transform_values do |answers|
        answers.to_h { |answer| [answer.criterion_id, answer.response_value] }
      end
    end

    # The caller holds the assessment lock while saving the review.
    def save_review(team_id:, reviewer_id:, source_team_id:, staff_review:, answers:)
      scope = reviews.where(team_id: team_id, reviewer_id: reviewer_id)
      previous = scope.first
      values = { source_team_id: source_team_id, staff_review: staff_review, submitted_at: Time.now }
      if previous
        scope.update(values)
        review_id = previous[:id]
      else
        review_id = reviews.insert(values.merge(team_id: team_id, reviewer_id: reviewer_id))
      end

      group = GroupProductResponse.where(review_id: review_id)
      external = ExternalProductResponse.where(review_id: review_id)
      group.delete
      external.delete
      target = source_team_id || staff_review ? group : external
      target.multi_insert(answers.map do |criterion_id, response|
        { review_id: review_id, criterion_id: criterion_id, response_value: response }
      end)
    end

    def targets_meeting_vote_minimum(source_ids)
      targets = source_ids.to_h { |source_id| [source_id, []] }
      each_student_review_pair(source_ids) do |source_id, target_id, completed, required|
        targets.fetch(source_id) << target_id if completed >= required
      end
      targets
    end

    def progress_summary(delivered_team_ids)
      deliveries = teams.map do |team_id, team|
        { name: team[:name], completed: delivered_team_ids.include?(team_id) ? 1 : 0, assigned: 1 }
      end
      students = teams.transform_values { |team| { name: team[:name], targets: [] } }
      each_student_review_pair(teams.keys) do |source_id, target_id, completed, required|
        students.fetch(source_id)[:targets] << {
          name: teams.fetch(target_id)[:name], completed: [completed, required].min, assigned: required
        }
      end
      students.each_value do |row|
        row[:completed] = row[:targets].sum { |target| target[:completed] }
        row[:assigned] = row[:targets].sum { |target| target[:assigned] }
      end
      evaluators = staff_and_external_progress(reviews.all, external_invitations.all, external_assignments.all)
                   .group_by { |row| row[:role] }
      { delivery: deliveries, student: students.values, teacher: evaluators.fetch(:teacher, []),
        external: evaluators.fetch(:external, []) }.transform_values do |entries|
        { completed: entries.sum { |entry| entry[:completed] }, total: entries.sum { |entry| entry[:assigned] },
          entries: entries }
      end
    end

    private def each_student_review_pair(source_ids)
      eligible_students = User.where(active: true, id: @assessment.course.students.select(:id)).select(:id)
      members_by_team = StudentTeam.where(team_id: source_ids, student_id: eligible_students)
                                   .all.group_by { |row| row[:team_id] }
      votes_by_pair = reviews.where(source_team_id: source_ids, staff_review: false).all
                             .group_by { |row| [row[:source_team_id], row[:team_id]] }

      source_ids.each do |source_id|
        members = members_by_team.fetch(source_id, []).map { |row| row[:student_id] }
        next if members.empty?

        required = @assessment[:product_voter_count] || members.length
        targets_for([source_id]).each do |target_id|
          votes = votes_by_pair.fetch([source_id, target_id], [])
          completed = votes.count { |row| members.include?(row[:reviewer_id]) }
          yield source_id, target_id, completed, required
        end
      end
    end

    def pending_by_team
      targets_meeting_vote_minimum(@teams.keys).to_h do |source_id, completed|
        [source_id, targets_for([source_id]).size - completed.size]
      end
    end

    def evaluator_progress(submitted_reviews, invitations, assignments, pending)
      groups = teams.map do |team_id, team|
        assigned = targets_for([team_id]).size
        { name: team[:name], role: :group, completed: assigned - pending.fetch(team_id), assigned: assigned }
      end
      staff_and_external_progress(submitted_reviews, invitations, assignments) + groups
    end

    private def staff_and_external_progress(submitted_reviews, invitations, assignments)
      course_id = @assessment[:course_id]
      staff_ids = [@assessment.course[:teacher_id]] |
                  AssistantTeacher.where(course_id: course_id).select_map(:teacher_id) |
                  teams.values.map { |team| team[:teacher_id] }
      staff_reviews, other_reviews = submitted_reviews.partition { |review| review[:staff_review] }
      staff_targets = staff_reviews.group_by { |review| review[:reviewer_id] }
      external_targets = other_reviews.select { |review| review[:source_team_id].nil? }
                                     .group_by { |review| review[:reviewer_id] }
      assignments_by_invitation = assignments.group_by { |assignment| assignment[:invitation_id] }

      staff = User.where(id: staff_ids.compact, active: true).order(:name, :id).map do |user|
        targets = staff_team_ids(user.id)
        reviewed = staff_targets.fetch(user.id, []).map { |review| review[:team_id] }
        reviewer_progress(user[:name], :teacher, targets, reviewed)
      end
      external = invitations.map do |invitation|
        targets = assignments_by_invitation.fetch(invitation[:id], []).map { |assignment| assignment[:team_id] }
        reviewed = external_targets.fetch(invitation[:user_id], []).map { |review| review[:team_id] }
        reviewer_progress(invitation[:name], :external, targets, reviewed)
      end
      staff + external
    end

    private def reviewer_progress(name, role, targets, reviewed)
      completed_ids = targets & reviewed
      target_progress = targets.map do |team_id|
        { name: teams.fetch(team_id)[:name], completed: completed_ids.include?(team_id) ? 1 : 0, assigned: 1 }
      end
      { name: name, role: role, completed: completed_ids.size, assigned: targets.size, targets: target_progress }
    end

    def self.valid_url?(value)
      uri = URI.parse(value)
      uri.is_a?(URI::HTTP) && !uri.host.to_s.empty? && uri.userinfo.nil?
    rescue URI::InvalidURIError
      false
    end
  end
end

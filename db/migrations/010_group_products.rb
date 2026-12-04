Sequel.migration do
  up do
    columns = schema(:assessments, reload: true).map(&:first)
    alter_table(:assessments) do
      add_column :product_assessment, TrueClass, null: false, default: false unless columns.include?(:product_assessment)
      add_column :product_voter_count, Integer unless columns.include?(:product_voter_count)
      add_column :product_self_evaluation, TrueClass, null: false, default: false unless columns.include?(:product_self_evaluation)
    end

    external_role = self[:roles].where(id: 'external_evaluator')
    external_role.insert(id: 'external_evaluator', description: 'Evaluador externo') if external_role.empty?

    file_type = database_type == :mysql ? :longblob : File
    create_table?(:group_products) do
      foreign_key :team_id, :teams, primary_key: true, on_delete: :cascade
      String :external_url, text: true
      String :filename
      column :file_data, file_type
      DateTime :submitted_at, null: false
    end

    create_table?(:external_evaluator_invitations) do
      primary_key :id
      foreign_key :course_id, :courses, null: false, on_delete: :cascade
      foreign_key :user_id, :users, on_delete: :cascade
      String :name, null: false
      String :email, null: false
      String :token_digest, size: 64, unique: true
      DateTime :expires_at
      DateTime :accepted_at
      DateTime :declined_at
      TrueClass :email_sent, null: false, default: false
      unique [:course_id, :email]
      unique [:course_id, :user_id]
    end

    create_table?(:external_product_assignments) do
      foreign_key :team_id, :teams, null: false, on_delete: :cascade
      foreign_key :invitation_id, :external_evaluator_invitations, null: false, on_delete: :cascade
      primary_key [:team_id, :invitation_id]
      index :invitation_id
    end

    create_table?(:group_product_reviews) do
      primary_key :id
      foreign_key :team_id, :group_products, key: :team_id, null: false, on_delete: :cascade
      foreign_key :source_team_id, :teams, on_delete: :cascade
      foreign_key :reviewer_id, :users, null: false, on_delete: :cascade
      DateTime :submitted_at, null: false
      unique [:team_id, :reviewer_id]
    end
  end

  down do
    drop_table(:group_product_reviews, :external_product_assignments, :external_evaluator_invitations, :group_products)
    self[:users].where(role_id: 'external_evaluator').update(role_id: 'guest')
    self[:roles].where(id: 'external_evaluator').delete
    alter_table(:assessments) do
      drop_column :product_self_evaluation
      drop_column :product_voter_count
      drop_column :product_assessment
    end
  end
end

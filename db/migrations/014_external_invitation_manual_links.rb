Sequel.migration do
  change do
    alter_table(:external_evaluator_invitations) do
      add_column :manual_token_digest, String, size: 64
      add_column :manual_expires_at, DateTime
      add_index :manual_token_digest, unique: true
    end
  end
end

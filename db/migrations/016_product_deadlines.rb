Sequel.migration do
  change do
    alter_table(:assessments) do
      add_column :separate_product_deadlines, TrueClass, default: false, null: false
      add_column :end_time_staff_evaluation, DateTime
    end
  end
end

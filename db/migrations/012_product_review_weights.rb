Sequel.migration do
  up do
    columns = schema(:assessments, reload: true).map(&:first)
    alter_table(:assessments) do
      add_column :product_student_weight, BigDecimal, size: [5, 2], default: 100, null: false unless columns.include?(:product_student_weight)
      add_column :product_teacher_weight, BigDecimal, size: [5, 2], default: 0, null: false unless columns.include?(:product_teacher_weight)
      add_column :product_external_weight, BigDecimal, size: [5, 2], default: 0, null: false unless columns.include?(:product_external_weight)
    end
  end

  down do
    alter_table(:assessments) do
      drop_column :product_external_weight
      drop_column :product_teacher_weight
      drop_column :product_student_weight
    end
  end
end

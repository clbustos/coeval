Sequel.migration do
  up do
    unless schema(:assessments, reload: true).any? { |column, _| column == :product_delivery_mode }
      alter_table(:assessments) do
        add_column :product_delivery_mode, String, size: 8, default: 'both', null: false
      end
    end
  end

  down do
    alter_table(:assessments) do
      drop_column :product_delivery_mode
    end
  end
end

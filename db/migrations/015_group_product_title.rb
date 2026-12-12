Sequel.migration do
  change do
    alter_table(:group_products) do
      add_column :title, String, text: true
    end
  end
end

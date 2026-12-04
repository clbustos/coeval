Sequel.migration do
  up do
    table_options = {}
    if database_type == :mysql
      criterion_column = from(Sequel[:information_schema][:COLUMNS])
        .where(TABLE_SCHEMA: Sequel.function(:DATABASE), TABLE_NAME: 'criteria', COLUMN_NAME: 'id')
        .select(Sequel[:CHARACTER_SET_NAME].as(:charset), Sequel[:COLLATION_NAME].as(:collate)).first
      unless criterion_column && criterion_column.values.all?
        raise Sequel::Error, 'Could not determine the MySQL character set and collation of criteria.id.'
      end
      table_options = criterion_column
    end

    create_response_tables = lambda do
      %i[group_product_responses external_product_responses].each do |table|
        create_table?(table, table_options) do
          foreign_key :review_id, :group_product_reviews, null: false, on_delete: :cascade
          String :criterion_id, size: 50, null: false
          foreign_key [:criterion_id], :criteria
          String :response_value, text: true, null: false
          primary_key %i[review_id criterion_id]
          index :criterion_id
        end
      end
    end

    # Check the MySQL foreign keys before removing any legacy reviews.
    mysql = database_type == :mysql
    create_response_tables.call if mysql

    review_columns = schema(:group_product_reviews, reload: true).map(&:first)
    legacy_columns = %i[technical content engagement] & review_columns
    add_staff_review = !review_columns.include?(:staff_review)

    # MySQL can commit the ALTER even if creation of a response table fails.
    unless legacy_columns.empty? && !add_staff_review
      self[:group_product_reviews].delete unless legacy_columns.empty?
      alter_table(:group_product_reviews) do
        legacy_columns.each { |column| drop_column column }
        add_column :staff_review, TrueClass, null: false, default: false if add_staff_review
      end
    end
    create_response_tables.call unless mysql
  end

  down do
    raise Sequel::Error, 'Product reviews with custom criteria cannot be converted to the original fixed rubric.'
  end
end

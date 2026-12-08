require "test_helper"

class RuboCop::Callbacksystems::Rails::ModelSchemaTest < ActiveSupport::TestCase
  include TemporaryProject

  test "columns reads attributes from Ruby dumps and expands reference columns" do
    create_file("db/schema.rb", <<~RUBY)
      ActiveRecord::Schema[8.1].define do
        create_table "invoices" do |table|
          table.string "code"
          table.references "customer", polymorphic: true
        end
      end
    RUBY
    create_file("db/audit_schema.rb", <<~RUBY)
      ActiveRecord::Schema[8.1].define do
        create_table "audit_entries" do |table|
          table.string "action"
        end
      end
    RUBY

    schema = model_schema

    assert_equal Set["code", "customer_id", "customer_type", "action"], schema.columns
    assert_same schema.columns, schema.columns
  end

  test "columns leaves the generated interface open for a SQL schema" do
    create_file("db/schema.rb", "ActiveRecord::Schema.define {}")
    create_file("db/audit_structure.sql", "CREATE TABLE audit_entries (id int);")

    assert_nil model_schema.columns
  end

  test "columns leaves the generated interface open for an unreadable Ruby schema" do
    create_file("db/schema.rb", "class MissingEnd")

    assert_nil model_schema.columns
  end

  test "columns cannot infer attributes when a schema computes table names" do
    create_file("db/schema.rb", <<~RUBY)
      ActiveRecord::Schema.define do
        create_table dynamic_table_name do |table|
          table.integer "total"
        end
      end
    RUBY

    assert_nil model_schema.columns
  end

  test "checksum changes when the schema outside the Ruby index changes" do
    path = create_file("db/schema.rb", "ActiveRecord::Schema.define {}")
    before = model_schema.checksum
    File.write(path, "ActiveRecord::Schema.define(version: 123) {}")

    assert_not_equal before, model_schema.checksum
  end

  test "checksum changes when a discovered schema disappears" do
    path = create_file("db/schema.rb", "ActiveRecord::Schema.define {}")
    before = model_schema.checksum
    schema = model_schema
    schema.columns
    File.delete(path)

    assert_not_equal before, schema.checksum
  end

  private
    def model_schema
      path = create_file("app/models/invoice.rb", "class Invoice < ApplicationRecord; end")
      flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?

      RuboCop::Callbacksystems::Rails::ModelSchema.new(RuboCop::ProjectIndexLoader.build_index([ path ]))
    end
end

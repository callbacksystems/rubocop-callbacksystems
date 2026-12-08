require "test_helper"

class RuboCop::Callbacksystems::Rails::ModelMethodsTest < ActiveSupport::TestCase
  Schema = Data.define(:columns)

  test "possibly_defines? checks the framework, generated attributes, and dynamic finders" do
    methods = model_methods(columns: Set["priority"])

    assert methods.possibly_defines?(:save, singleton: false)
    assert methods.possibly_defines?(:priority, singleton: false)
    assert methods.possibly_defines?(:find_by_priority, singleton: true)
    assert_not methods.possibly_defines?(:priority, singleton: true)
    assert_not methods.possibly_defines?(:reconcile, singleton: false)
  end

  test "possibly_defines? treats attributes as unknown without a Ruby schema" do
    methods = model_methods(columns: nil)

    assert methods.possibly_defines?(:priority, singleton: false)
    assert_not methods.possibly_defines?(:reconcile, singleton: true)
  end

  test "resolves? recognizes the exact framework boundary" do
    methods = model_methods(columns: nil)

    assert methods.resolves?("ActiveRecord::Base")
    assert methods.resolves?("ActiveSupport::Concern")
    assert_not methods.resolves?("Custom::Base")
  end

  private
    def model_methods(columns:)
      RuboCop::Callbacksystems::Rails::ModelMethods.new \
        RuboCop::Callbacksystems::Rails::FrameworkMethods.installed,
        schema: Schema.new(columns)
    end
end

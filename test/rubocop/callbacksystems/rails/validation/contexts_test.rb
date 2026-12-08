require "test_helper"

class RuboCop::Callbacksystems::Rails::Validation::ContextsTest < HelpersTestCase
  test "predicates places the exclusion ahead of user unless guards" do
    predicates = contexts_for("on: :checkout, except_on: :checkout").predicates

    assert_equal [ false ], predicates.fetch(:unless).map(&:matches)
    assert_empty contexts_for("on: :checkout, except_on: :preview").predicates
  end

  test "excludes_enabled_contexts? requires all enabled contexts and both options to be known" do
    assert contexts_for("on: [:create, :edit], except_on: [:edit, :create, :preview]").excludes_enabled_contexts?
    assert_not contexts_for("on: :create, except_on: current_context").excludes_enabled_contexts?
    assert_not contexts_for("on: :create, except_on: :create, **options").excludes_enabled_contexts?
    assert_not contexts_for("except_on: :create").excludes_enabled_contexts?
  end

  test "disabled? recognizes absent or empty enabled contexts" do
    assert contexts_for("on: nil").disabled?
    assert contexts_for("on: []").disabled?
    assert_not contexts_for("on: :create").disabled?
    assert_not contexts_for("except_on: :create").disabled?
  end

  private
    def contexts_for(keywords)
      statement = processed_source("validate(:check, #{keywords})").ast
      options = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(statement.last_argument)
      RuboCop::Callbacksystems::Rails::Validation::Contexts.new(options, through: statement)
    end
end

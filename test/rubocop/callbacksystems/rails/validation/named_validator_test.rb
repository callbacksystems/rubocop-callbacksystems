require "test_helper"

class RuboCop::Callbacksystems::Rails::Validation::NamedValidatorTest < HelpersTestCase
  test "references keeps guards evaluated before a context rejects the filter" do
    validator = validator_of("on: :checkout, except_on: :checkout, if: :normalize, unless: :later")

    assert_equal [ :normalize ], validator.references.map(&:value)
    assert_empty validator_of("on: [], if: :normalize").references
  end

  test "reachable? evaluates conditions and contexts for the individual validator" do
    assert validator_of("if: :normalize").reachable?
    assert_not validator_of("if: -> { false }").reachable?
    assert_not validator_of("on: :checkout, except_on: :checkout").reachable?
    assert_not validator_of("on: []").reachable?
  end

  private
    def validator_of(keywords)
      statement = processed_source("validates :name, #{keywords}").ast
      options = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(statement.last_argument)
      RuboCop::Callbacksystems::Rails::Validation::NamedValidator.new("PresenceValidator", options:, through: statement)
    end
end

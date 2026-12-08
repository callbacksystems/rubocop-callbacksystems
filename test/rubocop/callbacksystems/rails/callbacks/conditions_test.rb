require "test_helper"

class RuboCop::Callbacksystems::Rails::Callbacks::ConditionsTest < HelpersTestCase
  test "references_in includes predicate calls in execution order up to a known failure" do
    conditions = parsed_conditions("if: [ :ready?, -> { false }, :unreachable ], unless: :disabled?")

    assert_equal [ ":ready?" ], conditions.class.references_in(conditions.groups).map(&:source)
  end

  test "merging_skip appends each inverted predicate to the opposite group" do
    conditions = parsed_conditions("if: :ready?, unless: :disabled?")
    skip = parsed_conditions("if: :skipped?, unless: :applied?")
    predicates = conditions.class.merging_skip(conditions.groups, skip: skip.groups)

    assert_equal %i[ ready? applied? disabled? skipped? ], conditions.class.references_in(predicates).map(&:value)
  end

  test "references keeps possible predicates and the filter when a later options splat can replace a condition" do
    conditions = parsed_conditions("if: [ :ready?, -> { false } ], unless: -> { blocked? }, **options")
    skip = parsed_conditions("unless: :applied?")
    filter = processed_source(":check").ast

    assert_equal [ ":ready?", "-> { false }", ":applied?", "-> { blocked? }", ":check" ],
      conditions.references(filter:, skips: [ skip ]).map(&:source)
  end

  test "reaches_filter? checks merged guards after adding a conditional skip" do
    conditions = parsed_conditions("if: :ready?")
    skip = parsed_conditions("if: -> { true }")

    assert conditions.reaches_filter?
    assert_not conditions.reaches_filter?(skips: [ skip ])
  end

  test "known? is false when a later options splat can replace a condition" do
    assert_not parsed_conditions("if: :ready?, **options").known?
  end

  test "groups preserves condition order and provides an empty group when a key is absent" do
    groups = parsed_conditions("unless: :blocked?").groups

    assert_equal %i[ if unless ], groups.keys
    assert_empty groups.fetch(:if)
    assert_equal [ ":blocked?" ], groups.fetch(:unless).map { it.reference.source }
  end

  test "specified? detects the presence of a condition" do
    assert parsed_conditions("unless: :enabled?").specified?
    assert parsed_conditions("if: nil, unless: false").specified?
    assert_not parsed_conditions("raise: false").specified?
  end

  private
    def parsed_conditions(arguments)
      keywords = processed_source("configure(#{arguments})").ast.last_argument
      options = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(keywords)
      RuboCop::Callbacksystems::Rails::Callbacks::Conditions.new(options)
    end
end

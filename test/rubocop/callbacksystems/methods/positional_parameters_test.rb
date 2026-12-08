require "test_helper"

class RuboCop::Callbacksystems::Methods::PositionalParametersTest < HelpersTestCase
  test "bindings_for groups rest values and discards extra arguments without a rest slot" do
    parameters = processed_source("def deliver(first, *rest, last); end").ast.arguments.children
    layout = RuboCop::Callbacksystems::Methods::PositionalParameters.new(parameters)

    assert_equal({ first: [ :a ], rest: %i[ b c ], last: [ :d ] },
      layout.bindings_for(%i[ a b c d ]).transform_keys(&:name))

    fixed = RuboCop::Callbacksystems::Methods::PositionalParameters.new(parameters.take(1))

    assert_equal({ first: [ :a ] }, fixed.bindings_for(%i[ a b ]).transform_keys(&:name))
  end

  test "supplied_by reserves the last value for a trailing required parameter" do
    parameters = processed_source("def deliver(a = :default, *middle, message); end").ast.arguments.children
    layout = RuboCop::Callbacksystems::Methods::PositionalParameters.new(parameters)

    assert_equal [ :message ], layout.supplied_by(1).map(&:name)
    assert_equal %i[ a message ], layout.supplied_by(2).map(&:name)
    assert_equal %i[ a middle middle message ], layout.supplied_by(4).map(&:name)
  end

  test "supplied_by fills optional slots from the left and leaves keywords out" do
    parameters = processed_source("def deliver(first = 1, second = 2, keyword: 3); end").ast.arguments.children
    layout = RuboCop::Callbacksystems::Methods::PositionalParameters.new(parameters)

    assert_empty layout.supplied_by(0)
    assert_equal [ :first ], layout.supplied_by(1).map(&:name)
    assert_equal %i[ first second ], layout.supplied_by(2).map(&:name)
  end

  test "destructures_single_block_input? follows the Ruby block signature" do
    signatures = {
      "item," => true, "item,; scratch" => true, "item; scratch" => false, "item, **options" => false,
      "item" => false, "(item, label)" => false, "item = true, *labels" => false, "item, *labels" => true,
      "item = true, *labels, last" => true, "item = true, last = true, *labels" => true, "*labels" => false,
      "keyword:" => false
    }

    signatures.each do |signature, expected|
      parameters = processed_source("proc { |#{signature}| }").ast.arguments.children
      layout = RuboCop::Callbacksystems::Methods::PositionalParameters.new(parameters)

      if expected
        assert layout.destructures_single_block_input?, signature
      else
        assert_not layout.destructures_single_block_input?, signature
      end
    end
  end

  test "destructures_single_block_input? retains the input for a numbered parameter" do
    parameters = processed_source("proc { _1 }").ast.argument_list
    layout = RuboCop::Callbacksystems::Methods::PositionalParameters.new(parameters)

    assert_not layout.destructures_single_block_input?
  end
end

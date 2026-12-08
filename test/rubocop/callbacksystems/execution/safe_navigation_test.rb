require "test_helper"

class RuboCop::Callbacksystems::Execution::SafeNavigationTest < HelpersTestCase
  test "of reads the receiver of a safe call and of its assignments" do
    navigation = RuboCop::Callbacksystems::Execution::SafeNavigation
    sources = [ "record&.count", "record&.count += 1", "record&.count ||= 1", "record&.count &&= 1" ]

    sources.each do |source|
      assert_equal "record", navigation.of(processed_source(source).ast).receiver.source
    end

    assert_nil navigation.of(processed_source("record.count += 1").ast)
  end

  test "skipped? detects nil and still allows false to receive the call" do
    navigation = RuboCop::Callbacksystems::Execution::SafeNavigation
    known_nil = processed_source("record = nil; record&.count").ast.children.last

    assert navigation.of(known_nil).skipped?
    assert_not navigation.of(processed_source("false&.count").ast).skipped?
    assert_not navigation.of(processed_source("record&.count").ast).skipped?
  end

  test "guaranteed_inputs follows the receiver even when Ruby can omit the remaining inputs" do
    navigation = RuboCop::Callbacksystems::Execution::SafeNavigation
    examples = {
      "record&.count += amount" => %w[ record ],
      "nil&.update(value)" => %w[ nil ],
      "false&.update(value)" => %w[ false value ],
      "false&.count += amount" => %w[ false&.count amount ],
      "false&.count ||= amount" => %w[ false&.count ]
    }

    examples.each do |source, inputs|
      assert_equal inputs, navigation.of(processed_source(source).ast).guaranteed_inputs.map(&:source)
    end
  end
end

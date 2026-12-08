require "test_helper"

class RuboCop::Callbacksystems::Methods::ParameterDefaultsTest < HelpersTestCase
  test "evaluated_by reserves required parameters when finding omitted positional defaults" do
    parameters = processed_source("def register(before = first, *rest, required, mode: second); end")
      .ast.arguments.children
    defaults = RuboCop::Callbacksystems::Methods::ParameterDefaults.new(parameters)

    assert_equal %i[ first second ], defaults.evaluated_by(positional_count: 1).map(&:method_name)
    assert_equal [ :second ], defaults.evaluated_by(positional_count: 2).map(&:method_name)
    assert_equal %i[ first second ], defaults.evaluated_by(positional_count: nil).map(&:method_name)
  end

  test "evaluated_by keeps a keyword default only when its key can be absent" do
    parameters = processed_source("def register(flag: default_flag, label: default_label); end").ast.arguments.children
    defaults = RuboCop::Callbacksystems::Methods::ParameterDefaults.new(parameters)
    arguments = processed_source("register(flag: enabled, **unknown)").ast.last_argument
    keywords = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(arguments)

    assert_equal [ :default_label ], defaults.evaluated_by(positional_count: 0, keywords:).map(&:method_name)
  end
end

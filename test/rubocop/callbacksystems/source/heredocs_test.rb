require "test_helper"

class RuboCop::Callbacksystems::Source::HeredocsTest < HelpersTestCase
  test "closing_line_from finds the last terminator of heredocs opened together" do
    source = processed_source <<~RUBY
      render(<<~FIRST, <<~SECOND)
        First.
      FIRST
        Second.
      SECOND
      finish
    RUBY
    heredocs = RuboCop::Callbacksystems::Source::Heredocs.new(source.ast)

    assert_equal 5, heredocs.closing_line_from(1)
    assert_equal 6, heredocs.closing_line_from(6)
  end
end

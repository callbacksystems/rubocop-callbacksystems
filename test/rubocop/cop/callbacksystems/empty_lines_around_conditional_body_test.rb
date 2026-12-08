require_relative "../../../test_helper"

class EmptyLinesAroundConditionalBodyTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::EmptyLinesAroundConditionalBody

  test "removes runs at both edges of if elsif and else branches" do
    original = <<~RUBY
      if ready? &&
          available? then


        prepare

        submit

      elsif retryable?

        retry_later

      else

        # Keep the explanation with the branch.

        reject

      end
    RUBY
    corrected = <<~RUBY
      if ready? &&
          available? then
        prepare

        submit
      elsif retryable?
        retry_later
      else
        # Keep the explanation with the branch.

        reject
      end
    RUBY

    assert_offense original, count: 6
    assert_correction original, corrected
  end

  test "reads unless branches and nested conditionals in source order" do
    original = <<~RUBY
      unless allowed?

        if waiting?
          retry_later
        end

      else
        submit

      end
    RUBY
    corrected = <<~RUBY
      unless allowed?
        if waiting?
          retry_later
        end
      else
        submit
      end
    RUBY

    assert_offense original, count: 3
    assert_correction original, corrected
  end

  test "allows branch interiors condition modifiers ternaries and empty branches" do
    assert_no_offense <<~RUBY
      if available?

      else
        prepare

        submit
      end

      unless active?
        # A comment can introduce a branch.
        explain
      end

      submit if available?
      available? ? submit : retry_later
    RUBY
  end

  test "preserves heredoc text in a condition and body while removing gaps outside them" do
    original = <<~RUBY
      if accepted?(<<~TEXT)

        Header text.
      TEXT

        display(<<~TEXT)
          Some text.

          More text.
        TEXT

      end
    RUBY
    corrected = <<~RUBY
      if accepted?(<<~TEXT)

        Header text.
      TEXT
        display(<<~TEXT)
          Some text.

          More text.
        TEXT
      end
    RUBY

    assert_offense original, count: 2
    assert_correction original, corrected
  end

  test "starts the next branch after a heredoc declared before an inline else" do
    original = <<~RUBY
      if allowed? then display(<<~TEXT) else

        Some text.
      TEXT

        explain
      end
    RUBY
    corrected = <<~RUBY
      if allowed? then display(<<~TEXT) else

        Some text.
      TEXT
        explain
      end
    RUBY

    assert_offense original, count: 1
    assert_correction original, corrected
  end

  test "finds a branch after heredocs from sibling arguments without changing their text" do
    original = <<~RUBY
      render(<<~FIRST, <<~SECOND, if ready?

        First.
      FIRST

        Second.
      SECOND

        submit
      end)
    RUBY
    corrected = <<~RUBY
      render(<<~FIRST, <<~SECOND, if ready?

        First.
      FIRST

        Second.
      SECOND
        submit
      end)
    RUBY

    assert_offense original, count: 1
    assert_correction original, corrected
  end

  test "preserves blank lines inside a multiline string before an inline else" do
    assert_no_offense <<~RUBY
      if allowed?
        "Some text.

        " else
        explain
      end
    RUBY
  end

  test "reports a blank separator consumed by a line continuation without correcting it" do
    source = <<~'RUBY'
      if allowed? \

        submit
      end
    RUBY

    assert_uncorrectable_offense source, count: 1
    assert_no_correction source
  end

  test "removes whitespace on a blank line after a comment ending in a backslash" do
    source = <<~'RUBY'.sub("\n\n", "\n \t\n")
      if allowed? # Comment ending with \

        submit
      end
    RUBY
    corrected = <<~'RUBY'
      if allowed? # Comment ending with \
        submit
      end
    RUBY

    assert_offense source, count: 1
    assert_correction source, corrected
  end
end

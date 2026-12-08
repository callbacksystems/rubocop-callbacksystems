require "test_helper"

class RuboCop::Callbacksystems::Autocorrection::RehearsalTest < ActiveSupport::TestCase
  include TextEditing

  test "empty? is true for a correction that touches nothing" do
    assert_predicate rehearsal("value = 1 # note\n") { nil }, :empty?
  end

  test "as_replacements lists the edits the correction made" do
    replacements = rehearsal("value = 1\n") { it.replace("1", "2") }.as_replacements

    assert_equal [ "2" ], replacements.map(&:last)
  end

  test "parses? is true while the correction leaves valid syntax" do
    assert_predicate rehearsal("value = 1\n") { it.replace("1", "2") }, :parses?
  end

  test "parses? is false once the correction breaks the syntax" do
    assert_not_predicate rehearsal("value = 1\n") { it.replace("1", "(") }, :parses?
  end

  test "parses? checks rewrites with each Prism engine" do
    source = "value = 1 # note\n"

    prism_engines.each do |parser_engine|
      assert_predicate rehearsal(source, parser_engine:) { it.replace("1", "2") }, :parses?
      assert_not_predicate rehearsal(source, parser_engine:) { it.replace("1", "(") }, :parses?
    end
  end

  test "keeps_comments? is true while every comment survives" do
    assert_predicate rehearsal("value = 1 # note\n") { it.replace("1", "2") }, :keeps_comments?
  end

  test "keeps_comments? is false once a comment is gone" do
    assert_not_predicate rehearsal("value = 1 # note\n") { it.replace("1 # note", "2") }, :keeps_comments?
  end

  test "keeps_comments? counts a comment written twice" do
    source = "a = 1 # note\nb = 2 # note\n"

    assert_not_predicate rehearsal(source) { it.replace("2 # note", "3") }, :keeps_comments?
  end

  test "keeps_comments? does not mistake comment text inside a string for a comment" do
    source = "message = \"# note\"\nvalue = 1 # note\n"

    assert_not_predicate rehearsal(source) { it.replace("value = 1 # note", "value = 2") }, :keeps_comments?
  end

  test "keeps_comments? checks rewrites with each Prism engine" do
    source = "=begin\nNote\n=end\nvalue = 1 # detail\n"

    prism_engines.each do |parser_engine|
      assert_predicate rehearsal(source, parser_engine:) { it.replace("1", "2") }, :keeps_comments?
      assert_not_predicate rehearsal(source, parser_engine:) { it.remove("# detail") }, :keeps_comments?
    end
  end

  private
    def rehearsal(source, parser_engine: :default, &correction)
      processed = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, parser_engine:)
      RuboCop::Callbacksystems::Autocorrection::Rehearsal.new(edits_for(correction), processed)
    end

    def prism_engines
      %i[ parser_prism prism ].select do |parser_engine|
        RuboCop::ProcessedSource.new("", RUBY_VERSION.to_f, parser_engine:).valid_syntax?
      rescue ArgumentError => error
        raise unless error.message.start_with?("The keyword argument `parser_engine` accepts")

        false
      end
    end
end

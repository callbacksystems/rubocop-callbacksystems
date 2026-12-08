require "test_helper"

class RuboCop::Callbacksystems::Rails::Callbacks::ContinuationTest < HelpersTestCase
  test "parameter identifies the named Ruby block parameter of a method callback" do
    assert_equal :resume, continuation_for("def around(&resume); end").parameter.name
    assert_nil continuation_for("def around; end").parameter
  end

  test "parameter identifies the second argument of a callable callback" do
    assert_equal :resume, continuation_for("proc { |record, resume| record }").parameter.name
    assert_nil continuation_for("proc { |record| record }").parameter
  end

  test "accessible? detects implicit forwarding of the callback block" do
    assert continuation_for("def around(...) = dispatch(...)").accessible?
    assert continuation_for("def around(&) = dispatch(&)").accessible?
    assert continuation_for("def around = super").accessible?
    assert_not continuation_for("def around = dispatch(&other)").accessible?
  end

  test "accessible? ignores local reads in a method without a block parameter" do
    assert_not continuation_for("def around; status = :gone; head(status); end").accessible?
  end

  test "accessible? accounts for scope inspection and block destructuring" do
    assert continuation_for('def around = eval("yield")').accessible?
    assert continuation_for("def around(&action) = dispatch(binding)").accessible?
    assert continuation_for("proc { |record, (resume, extra)| resume.call }").accessible?
  end

  private
    def continuation_for(source)
      RuboCop::Callbacksystems::Rails::Callbacks::Continuation.new(processed_source(source).ast)
    end
end

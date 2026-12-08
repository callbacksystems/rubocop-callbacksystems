require "test_helper"

class RuboCop::Callbacksystems::Rails::ActionController::CallbackTest < HelpersTestCase
  test "static_filters? requires every filter to be readable" do
    assert callback_for("before_action :audit, &-> { prepare }").static_filters?
    assert_not callback_for("before_action :audit, opaque_filter").static_filters?
  end

  test "blocks returns the callable bodies of the registered filters" do
    callback = callback_for("before_action :audit, -> { prepare }")

    assert_equal [ "-> { prepare }" ], callback.blocks.map(&:source)
    assert_empty callback_for("skip_before_action :audit").blocks
    assert_empty callback_for("after_commit -> { prepare }").blocks
  end

  test "kind identifies framework macros and process action chain registrations" do
    assert_equal :before, callback_for("prepend_before_action :audit").kind
    assert_equal :after, callback_for("set_callback :process_action, :after, :audit").kind
    assert_nil callback_for("other.around_action :audit").kind
    assert_nil callback_for("set_callback :save, :around, :audit").kind
  end

  test "process_action_registration? distinguishes generic callbacks on the process action chain" do
    assert callback_for("skip_callback :process_action, :before, :audit").process_action_registration?
    assert_not callback_for("before_action :audit").process_action_registration?
    assert_not callback_for("ready = false").process_action_registration?
  end

  test "skipped? identifies shorthand and generic skips" do
    assert callback_for("skip_after_action :audit").skipped?
    assert callback_for("skip_callback :process_action, :after, :audit").skipped?
    assert_not callback_for("set_callback :process_action, :after, :audit").skipped?
    assert_not callback_for("ready = false").skipped?
  end

  test "known_filters retains readable positional and attached filters" do
    callback = callback_for("before_action :audit, opaque_filter do; prepare; end")

    assert_equal [ ":audit", "before_action :audit, opaque_filter do; prepare; end" ],
      callback.known_filters.map { it.reference.source }
  end

  private
    def callback_for(source)
      statement = processed_source(source).ast
      declaration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.new(statement)
      RuboCop::Callbacksystems::Rails::ActionController::Callback.new(declaration)
    end
end

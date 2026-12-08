require "test_helper"

class RuboCop::Callbacksystems::Rails::Callbacks::ArgumentsTest < HelpersTestCase
  test "filter_values removes a trailing options hash inside the expansion" do
    list = arguments_from("before_action(*[:audit, { only: :show }], &tracker)")

    assert_equal [ ":audit", "&tracker" ], list.filter_values.map(&:source)
  end

  test "values expands nested arrays, drops nil arguments and keeps an opaque splat" do
    list = arguments_from(<<~RUBY)
      selected = [ :first, *[:second] ]
      before_action(*selected, *nil, *rest, &nil)
    RUBY

    assert_equal [ ":first", ":second", "*rest" ], list.values.map(&:source)
  end

  test "values preserves a positional splat if the array may have changed" do
    list = arguments_from(<<~RUBY)
      selected = [ :audit ]
      selected.clear
      skip_before_action(*selected)
    RUBY

    assert_equal [ "*selected" ], list.values.map(&:source)
  end

  test "values preserves an anonymously forwarded block" do
    ast = processed_source("def register(&); before_action(:audit, &); end").ast
    invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(ast.body)
    arguments = RuboCop::Callbacksystems::Rails::Callbacks::Arguments.new(invocation)

    assert_equal [ ":audit", "&" ], arguments.values.map(&:source)
  end

  test "values discards empty keyword wrappers but keeps positional and opaque hashes" do
    assert_equal [ ":audit" ], arguments_from("empty = {}; before_action(:audit, **empty)").values.map(&:source)
    assert_equal [ ":audit", "{}" ], arguments_from("before_action(:audit, {})").values.map(&:source)
    assert_equal [ "{ only: :show }" ],
      arguments_from("before_action(:audit, { only: :show }, **nil)").values.drop(1).map(&:source)
    assert_equal [ ":audit", "**options" ], arguments_from("before_action(:audit, **options)").values.map(&:source)
    assert_equal [ "**nil" ], arguments_from("before_action(*[**nil])").values.map(&:source)
  end

  test "values keeps an empty positional hash inside a reflective splat" do
    arguments = arguments_from("send(*[:before_action, :audit, **nil])")

    assert_equal [ ":audit", "**nil" ], arguments.values.map(&:source)
  end

  test "option_entries accepts a positional hash in a callback option proxy" do
    list = arguments_from("with_options({ only: :show })")

    assert_equal [ "only: :show" ], list.option_entries.map(&:source)
  end

  test "option_entries retains an opaque keyword input from a bound parameter" do
    ast = processed_source("->(input) { before_action(:audit, only: :show, **input) }.call(runtime_options)").ast
    helper = RuboCop::Callbacksystems::Execution::CallableInvocation.of(ast)
    invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new \
      helper.body, argument_bindings: helper.bindings_over(nil)
    list = RuboCop::Callbacksystems::Rails::Callbacks::Arguments.new(invocation)

    assert_equal [ "only: :show", "**input" ], list.option_entries.map(&:source)
  end

  test "option_input reads a hash passed to with_options in a positional splat" do
    list = arguments_from("with_options(*[{ only: :show }])")

    assert_equal "{ only: :show }", list.option_input.source
  end

  test "value_at resolves an immutable positional argument" do
    arguments = arguments_from("event = :validate; set_callback(event, :check)")

    assert_equal :validate, arguments.value_at(0).value
    assert_nil arguments.value_at(3)
  end

  test "keyword_options resolves a splat while leaving positional hashes out" do
    keywords = arguments_from("settings = { on: :create }; validate(:check, **settings)")

    assert_equal :create, keywords.keyword_options.option_for(:on).value.value
    assert_empty arguments_from("validate(:check, { on: :create })").keyword_options.elements
  end

  test "keyword_input recognizes direct keywords and both sides of full forwarding" do
    call = processed_source("def copy(...); validate(...); end").ast.body
    invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
    forwarded = RuboCop::Callbacksystems::Rails::Callbacks::Arguments.new(invocation)

    assert_equal "on: :create", arguments_from("validate(:check, on: :create)").keyword_input.source
    assert_nil arguments_from("validate(*[:check, on: :create])").keyword_input
    assert_equal "...", forwarded.keyword_input.source
    assert_equal [ "..." ], forwarded.positional_values.map(&:source)
  end

  test "positional_values preserves braced hashes and leaves keyword arguments out" do
    list = arguments_from("validate(:audit, { on: :create }, if: allowed?, &tracker)")

    assert_equal [ ":audit", "{ on: :create }" ], list.positional_values.map(&:source)
  end

  private
    def arguments_from(source)
      ast = processed_source(source).ast
      registration = ast.begin_type? ? ast.children.last : ast
      invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(registration)

      RuboCop::Callbacksystems::Rails::Callbacks::Arguments.new(invocation)
    end
end

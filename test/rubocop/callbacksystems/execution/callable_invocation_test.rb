require "test_helper"

class RuboCop::Callbacksystems::Execution::CallableInvocationTest < HelpersTestCase
  test "of only follows normalized calls to a literal callable" do
    invocation = RuboCop::Callbacksystems::Execution::CallableInvocation

    assert_nil invocation.of(nil)
    assert_nil invocation.of(processed_source("nil").ast)
    assert_nil invocation.of(processed_source("result.first").ast)
    assert_nil invocation.of(processed_source("result.public_send(:size)").ast)
    assert_nil invocation.of(processed_source("result.public_send(:call)").ast)
  end

  test "of leaves a receiverless call unresolved" do
    source = processed_source("call").ast

    assert_nil RuboCop::Callbacksystems::Execution::CallableInvocation.of(source)
  end

  test "of supplies the body and normalized arguments of a reflective invocation" do
    source = processed_source("(proc { audit }).public_send(:call, recipient)").ast
    invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.of(source)

    assert_same source, invocation.call
    assert_equal "proc { audit }", invocation.callable.source
    assert_equal "audit", invocation.body.source
    assert_equal %w[ recipient ], invocation.arguments.map(&:source)
    assert_predicate invocation, :visible?
  end

  test "return_consumed? distinguishes a lambda's own return from an earlier proc's return" do
    source = processed_source("stop = proc { return }; runner = -> { stop.call; return }").ast
    proc_body, lambda_body = source.children.map(&:expression)
    consumed = RuboCop::Callbacksystems::Execution::CallableInvocation

    assert consumed.return_consumed?(lambda_body.body.children.last, by: lambda_body)
    assert_not consumed.return_consumed?(proc_body.body, by: lambda_body)
  end

  test "return_scope_of finds a nonlocal return's method and a lambda's own scope" do
    source = processed_source("def register; invoke { return }; invoke(&-> { return }); end").ast
    block, lambda_call = source.body.children
    lambda = lambda_call.last_argument.children.first
    invocation = RuboCop::Callbacksystems::Execution::CallableInvocation

    assert_same source, invocation.return_scope_of(block.body)
    assert_same lambda, invocation.return_scope_of(lambda.body)
  end

  test "first_argument reads the same effective input as the parameter bindings" do
    call = processed_source("register(:show)").ast
    dispatch = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
    argument = processed_source(":edit").ast
    invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.new(call, dispatch:, arguments: [ argument ])

    assert_same argument, invocation.first_argument
  end

  test "arguments use the effective input across a proxy" do
    definition, call = processed_source("def register(action); action; end; register(:show)").ast.children
    dispatch = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
    argument = processed_source(":edit").ast
    invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.new \
      call, dispatch:, definition:, arguments: [ argument ]

    assert_equal [ argument ], invocation.arguments
    assert_same argument, invocation.argument_value_of(definition.body)
  end

  test "visible? follows an exact method binding whose uses invoke that method" do
    source = <<~RUBY
      guard = proc { return }
      operation = guard.public_method(:call)
      operation.call
    RUBY
    invocation = invocation_from(source)

    assert_predicate invocation, :visible?
    assert_not_predicate invocation_from(source.sub("operation.call", "register(operation); operation.call")), :visible?
    assert_not_predicate invocation_from(source.sub("operation.call", "operation.call(operation)")), :visible?
  end

  test "parameters reads explicit parameters and numbered block parameters" do
    explicit = invocation_from("guard = ->(value, enabled: true) {}; guard.call(false)")
    numbered = invocation_from("guard = lambda { observe(_1) }; guard.call(:ready)")

    assert_equal %i[ arg kwoptarg ], explicit.parameters.map(&:type)
    assert_equal [ :_1 ], numbered.parameters.map(&:name)
  end

  test "expressions visits omitted defaults followed by the body" do
    source = "guard = ->(item = current_item, priority: current_priority) { publish }; guard.call"
    invocation = invocation_from(source)

    assert_equal %w[ current_item current_priority publish ], invocation.expressions.map(&:source)
    assert_equal %w[ current_item current_priority ], invocation.guaranteed_defaults.map(&:source)
    assert_equal %w[ publish ], invocation_from(source.sub("guard.call", "guard.call(item, priority: priority)"))
      .expressions.map(&:source)
    assert_equal %w[ current_item ], invocation_from(source.sub("guard.call", "guard.call(**options)"))
      .guaranteed_defaults.map(&:source)
    assert_empty invocation_from(source.sub("guard.call", "guard.call(*arguments, **options)")).guaranteed_defaults
  end

  test "expressions excludes lambda bodies with statically incompatible arguments" do
    options = {
      "->(required) { publish }.call" => false,
      "->(required) { publish }.call(1, 2)" => false,
      "->(required, *others) { publish }.call(1, 2)" => true,
      "->(key:) { publish }.call" => false,
      "->(key:, **other) { publish }.call(key: 1, anything: 2)" => true
    }

    options.each do |source, executable|
      invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.of(processed_source(source).ast)

      assert_equal executable, invocation.executable?
      assert_equal(executable ? %w[ publish ] : [], invocation.expressions.to_a.map(&:source))
    end
  end

  test "expressions respects explicit keyword names and proc destructuring" do
    source = "guard = proc { |item, category = default_value| publish }; guard.call([1, 2])"
    invocation = invocation_from(source)

    assert_equal %w[ publish ], invocation.expressions.map(&:source)
    assert_equal %w[ default_value publish ], invocation_from(source.sub("[1, 2]", "1")).expressions.map(&:source)
    assert_empty invocation_from(source.sub("[1, 2]", "opaque")).guaranteed_defaults
    assert_predicate invocation_from("guard = ->(**nil) {}; guard.call(**nil)"), :executable?
    assert_not_predicate invocation_from("guard = ->(key: nil) {}; guard.call(other: nil)"), :executable?
  end

  test "expressions accepts numbered and implicit callable parameters" do
    source = "guard = lambda { publish(_1) }; guard.call(entry)"

    assert_equal %w[ publish(_1) ], invocation_from(source).expressions.map(&:source)
    assert_equal %w[ publish(it) ], invocation_from(source.sub("_1", "it")).expressions.map(&:source)
  end

  test "expressions leaves forwarded keyword arguments unresolved rather than absent" do
    outer = method_body("def relay(...); visit = ->(label:) { publish }; visit.call(...); end")
    invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.of(outer.children.last)

    assert_predicate invocation, :executable?
    assert_equal %w[ publish ], invocation.expressions.map(&:source)
  end

  test "arguments_with_defaults preserves supplied positionals with an omitted keyword" do
    invocation = invocation_from("register = ->(name, only: :edit) {}; register.call(:track)")
    name, keywords = invocation.arguments_with_defaults
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(keywords)

    assert_equal :track, name.value
    assert_equal :edit, options.option_for(:only).value.value
    assert_nil invocation_from("register = ->(only: current_action) {}; register.call").arguments_with_defaults
  end

  test "positional_rest is available only for a rest parameter with known arity" do
    source = "register = ->(first, *remaining, last) {}; register.call(:first, :extra, :last)"

    assert_equal [ :extra ], invocation_from(source).positional_rest.map(&:value)
    assert_nil invocation_from(source.sub("*remaining", "extra")).positional_rest
    assert_nil invocation_from(source.sub(":first, :extra, :last", "*filters")).positional_rest
  end

  test "positional_rest binds supplied keyword syntax as a positional hash when only positional parameters exist" do
    source = "register = ->(*) {}; register.call(only: :edit)"
    reader = RuboCop::Callbacksystems::Hashes::KeywordOptions
    positional, = invocation_from(source).positional_rest

    assert_not reader.bare_hash?(positional)
    assert_equal :edit, reader.new(positional).option_for(:only).value.value
    assert_equal [ "{ only: :edit }" ], invocation_from(source.sub("only: :edit", "{ only: :edit }"))
      .positional_rest.map(&:source)
    assert_empty invocation_from(source.sub("only: :edit", "**nil")).positional_rest
  end

  test "positional_rest leaves opaque expansions and possible legacy keyword rest unbound" do
    opaque = "register = ->(*) {}; register.call(**opaque)"
    marked = "register = ->(*) {}; register.ruby2_keywords; register.call(only: :edit)"

    assert_nil invocation_from(opaque).positional_rest
    assert_nil invocation_from(marked).positional_rest
  end

  test "bindings_over supplies the concrete outer argument used by a nested callable" do
    outer = invocation_from(<<~RUBY)
      invoke = ->(enable) do
        inner = ->(flag) { flag }
        inner.call(enable)
      end
      invoke.call(false)
    RUBY
    inner = RuboCop::Callbacksystems::Execution::CallableInvocation.of(outer.body.children.last)

    assert inner.bindings_over(outer.bindings_over(nil)).value_of(inner.body).false_type?
    assert inner.bindings_over(nil).value_of(inner.body).lvar_type?
    assert_nil inner.bindings_over(nil).value_of(nil)
  end

  test "bindings_over only retains a mutable string argument before another read can change it" do
    source = 'invoke = ->(mode) { change(mode); mode }; invoke.call("draft")'
    touched = invocation_from(source)
    untouched = invocation_from(source.sub("change(mode); ", ""))

    assert touched.bindings_over(nil).value_of(touched.body.children.last).lvar_type?
    assert_equal "draft", untouched.bindings_over(nil).value_of(untouched.body).value
  end

  test "bindings_over follows copied parameters to known immutable values" do
    source = <<~RUBY
      dispatch = ->(write:) do
        first = write
        should_write = first
        observe(first)
        should_write
      end
      dispatch.call(write: false)
    RUBY
    skipped = invocation_from(source)
    executed = invocation_from(source.sub("write: false", "write: true"))

    assert_predicate skipped.bindings_over(nil).value_of(skipped.body.children.last), :false_type?
    assert_predicate executed.bindings_over(nil).value_of(executed.body.children.last), :true_type?
  end

  test "bindings_over follows mutable arguments only while the parameter and its copies are unmodified" do
    source = 'dispatch = ->(mode) { selected = mode; selected }; dispatch.call("draft")'
    untouched = invocation_from(source)
    changed_copy = invocation_from(source.sub("; selected }", "; selected.clear; selected }"))
    changed_parameter = invocation_from(source.sub("; selected }", "; mode.clear; selected }"))

    assert_equal "draft", untouched.bindings_over(nil).value_of(untouched.body.children.last).value
    assert_predicate changed_copy.bindings_over(nil).value_of(changed_copy.body.children.last), :lvar_type?
    assert_predicate changed_parameter.bindings_over(nil).value_of(changed_parameter.body.children.last), :lvar_type?
  end

  test "bindings_over leaves a shadowed parameter unresolved in an inner block" do
    invocation = invocation_from("guard = ->(state) { items.each { |state| observe(state) } }; guard.call(session)")
    read = invocation.body.body.first_argument

    assert_same read, invocation.bindings_over(nil).value_of(read)
  end

  test "bindings_over exposes a rest parameter as an array of the remaining inputs" do
    invocation = invocation_from("guard = ->(*state) { observe(state) }; guard.call(:ready)")
    value = invocation.bindings_over(nil).value_of(invocation.body.first_argument)

    assert_predicate value, :array_type?
    assert_equal [ :ready ], value.values.map(&:value)
  end

  test "bindings_over evaluates explicit recursive arguments in the caller and defaults in the callee" do
    definition, call = processed_source(<<~RUBY).ast.children
      def relay(original: false, copied: original)
        observe(copied)
        relay(original: true, copied: original)
      end
      relay
    RUBY
    dispatch = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
    first = RuboCop::Callbacksystems::Execution::CallableInvocation.new(call, dispatch:, definition:).bindings_over(nil)
    recursive = definition.body.children.last
    dispatch = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(recursive)
    next_call = RuboCop::Callbacksystems::Execution::CallableInvocation.new(recursive, dispatch:, definition:)
    read = definition.body.children.first.first_argument

    assert_predicate first.value_of(read), :false_type?
    assert_predicate next_call.bindings_over(first).value_of(read), :false_type?
  end

  test "bindings_over supplies a complete recursion key only for known immutable arguments" do
    source = "guard = ->(revisit, reset: false, &work) {}; guard.call(true)"

    assert_equal %w[ true false ], invocation_from(source).bindings_over(nil).literal_arguments.map(&:source)
    assert_nil invocation_from(source.sub("call(true)", "call(unknown)")).bindings_over(nil).literal_arguments
    assert_nil invocation_from(source.sub("call(true)", "call('draft')")).bindings_over(nil).literal_arguments
    assert_nil invocation_from("guard = ->(*arguments) {}; guard.call(true)").bindings_over(nil).literal_arguments
    assert_nil invocation_from("guard = ->(value) {}; guard.call(*unknown)").bindings_over(nil).literal_arguments
  end

  test "argument_value_of uses the exact declaration and a parameter with no assignments" do
    invocation = invocation_from("guard = ->(state = false) { state }; guard.call")
    modified = invocation_from("guard = ->(flag) { flag = true; flag }; guard.call(false)")
    captured = invocation_from("guard = ->(flag) { /(?<flag>enabled)/ =~ label; flag }; guard.call(false)")

    assert invocation.argument_value_of(invocation.body).false_type?
    assert_nil modified.argument_value_of(modified.body.children.last)
    assert_nil captured.argument_value_of(captured.body.children.last)
    assert_nil invocation.argument_value_of(invocation.first_argument)
  end

  test "argument_value_of binds a single array according to the block signature" do
    source = "guard = proc { |enabled,| enabled }; guard.call([false, :unused])"
    destructured = invocation_from(source)
    retained = invocation_from(source.sub("|enabled,|", "|enabled = true, *labels|"))

    assert_predicate destructured.argument_value_of(destructured.body), :false_type?
    assert_predicate retained.argument_value_of(retained.body), :array_type?
  end

  test "argument_value_of preserves the positional array when a proc gets keywords" do
    source = "check = proc { |enabled, label, active: true| enabled }; check.call([false, :draft]"
    positional = invocation_from("#{source})")

    assert_predicate positional.argument_value_of(positional.body), :false_type?

    [ "active: true", "**{}", "**nil" ].each do |keywords|
      invocation = invocation_from("#{source}, #{keywords})")

      assert_predicate invocation.argument_value_of(invocation.body), :array_type?
    end
  end

  test "argument_value_of preserves earlier reads and leaves reordered execution uncertain" do
    invocation = invocation_from("guard = ->(flag) { saved = flag; flag = opaque; saved }; guard.call(false)")
    captured = invocation_from \
      "guard = ->(flag) { runner = -> { flag }; flag = opaque; runner.call }; guard.call(false)"
    repeated = invocation_from("guard = ->(flag) { while ready?; log(flag); end; flag = opaque }; guard.call(false)")

    assert_predicate invocation.argument_value_of(invocation.body.children.first.expression), :false_type?
    assert_nil captured.argument_value_of(captured.body.each_node(:lvar).first)
    assert_nil repeated.argument_value_of(repeated.body.each_node(:lvar).first)
  end

  test "value_of distrusts assignments from defaults that the invocation can evaluate" do
    source = "guard = ->(enabled, prepare = (enabled = true)) { enabled }; guard.call(false)"
    resets = invocation_from(source)
    supplied = invocation_from(source.sub("guard.call(false)", "guard.call(false, false)"))
    parameter = resets.callable.argument_list.first

    assert_nil resets.value_of(parameter)
    assert supplied.value_of(supplied.callable.argument_list.first).false_type?
  end

  test "value_of leaves a block parameter to block forwarding" do
    invocation = invocation_from("guard = ->(&callback) { callback }; guard.call(&handler)")

    assert_nil invocation.argument_value_of(invocation.body)
  end

  test "consumes_exit? keeps jumps local to the invoked lambda" do
    invocation = invocation_from("guard = -> { return :inside if expected?; next }; guard.__send__(:call)")
    return_statement, next_statement = invocation.body.each_node(:return, :next).to_a

    assert invocation.consumes_exit?(return_statement)
    assert invocation.consumes_exit?(next_statement)
  end

  test "consumes_return? lets a nonlocal proc return leave its caller" do
    invocation = invocation_from("guard = proc { return }; guard.send(:call)")

    assert_not invocation.consumes_return?(invocation.body)
  end

  test "strict_arguments? accepts a known method and lambda but leaves procs permissive" do
    definition, call = processed_source("def required(value) = value; required").ast.children
    dispatch = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
    invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.new(call, dispatch:, definition:)

    assert_predicate invocation, :strict_arguments?
    assert_not_predicate invocation, :executable?
    assert_predicate invocation_from("guard = -> {}; guard.call"), :strict_arguments?
    assert_not_predicate invocation_from("guard = proc {}; guard.call"), :strict_arguments?
  end

  test "lambda? distinguishes arrow and Kernel lambdas from ordinary procs" do
    assert_predicate invocation_from("guard = -> {}; guard.call"), :lambda?
    assert_predicate invocation_from("guard = Kernel.lambda {}; guard.call"), :lambda?
    assert_not_predicate invocation_from("guard = Proc.new {}; guard.call"), :lambda?
  end

  private
    def invocation_from(source)
      RuboCop::Callbacksystems::Execution::CallableInvocation.of(processed_source(source).ast.children.last)
    end
end

require "test_helper"

class RuboCop::Callbacksystems::Methods::ReflectiveCallTest < HelpersTestCase
  test "of wraps calls and leaves absent or non-call nodes alone" do
    reflective_call = RuboCop::Callbacksystems::Methods::ReflectiveCall

    assert_equal :find, reflective_call.of(processed_source("Article.public_send(:find, 1)").ast).operation
    assert_nil reflective_call.of(processed_source("Article").ast)
    assert_nil reflective_call.of(nil)
  end

  test "singleton_definition_of recognizes the direct and reflective macro" do
    calls = RuboCop::Callbacksystems::Methods::ReflectiveCall
    direct = processed_source("model.define_singleton_method(:publish) {}").ast.send_node
    indirect = processed_source("model.public_send(:define_singleton_method, :publish) {}").ast.send_node

    assert_equal :publish, calls.singleton_definition_of(direct).installed_name
    assert_equal :publish, calls.singleton_definition_of(indirect).installed_name
    assert_nil calls.singleton_definition_of(processed_source("model.public_send(:define_method, :publish)").ast)
    assert_nil calls.singleton_definition_of(processed_source("model = nil").ast)
    assert_nil calls.singleton_definition_of(nil)
  end

  test "singleton_definition_of finds the original object when defining through its singleton class" do
    source = processed_source(<<~RUBY).ast
      model = Contact
      metaclass = model.singleton_class
      metaclass.public_send(:define_method, :publish) {}
    RUBY
    definition = RuboCop::Callbacksystems::Methods::ReflectiveCall.singleton_definition_of(source.children.last.send_node)

    assert_equal :publish, definition.installed_name
    assert_equal "model", definition.receiver.source
    assert_equal "Contact", definition.resolved_receiver.source
  end

  test "bound_method_lookup_of resolves captured methods through stable locals" do
    root = processed_source(<<~RUBY).ast
      target = worker.public_method(:deliver)
      relay(target)
    RUBY
    calls = RuboCop::Callbacksystems::Methods::ReflectiveCall

    assert_equal :deliver, calls.bound_method_lookup_of(root.children.last.first_argument).first_argument.value
    assert_nil calls.bound_method_lookup_of(root.children.last)
  end

  test "selector_of follows immutable symbols and rejects a possibly changed string" do
    ast = processed_source(<<~RUBY).ast
      name = "arel"
      captured = name
      name.replace("count")
      book.method(captured)
      book.method(:count)
    RUBY
    string_call, symbol_call = ast.children.last(2)

    assert_nil RuboCop::Callbacksystems::Methods::ReflectiveCall.selector_of(string_call.first_argument)
    assert_equal :count, RuboCop::Callbacksystems::Methods::ReflectiveCall.selector_of(symbol_call.first_argument)
  end

  test "selectors_in returns the possible names for calls and undef with interpolated selectors" do
    names = %i[ const_get const_set class_eval ]
    expected = %i[ const_get const_set ]
    dispatch = invocation(%q[owner.send("const_#{operation}", :Target)])
    undefined = processed_source(%q(undef :"const_#{operation}")).ast
    reflective_call = RuboCop::Callbacksystems::Methods::ReflectiveCall

    assert_equal expected, dispatch.selectors_in(names)
    assert_equal expected, reflective_call.selectors_in(names, argument: undefined.children.first)
  end

  test "possible_kernel_receiver? recognizes implicit calls and explicit Kernel aliases" do
    root = processed_source(<<~RUBY).ast
      source_loader = ::Kernel
      source_loader.public_send(:load, path)
      load path
      relation.load
    RUBY
    reflective_call = RuboCop::Callbacksystems::Methods::ReflectiveCall
    _, explicit, implicit, other = root.children

    assert reflective_call.new(explicit).possible_kernel_receiver?
    assert reflective_call.new(implicit).possible_kernel_receiver?
    assert_not reflective_call.new(other).possible_kernel_receiver?
  end

  test "possible_kernel_receiver? uses the resolved identity when the caller provides one" do
    assert invocation("Loader.load(path)").possible_kernel_receiver? { "Kernel" }
    assert_not invocation("Kernel.load(path)").possible_kernel_receiver? { "App::Kernel" }
  end

  test "on_self? uses the receiver of a bound method" do
    assert invocation("method(:define_singleton_method).call(:method_added)").on_self?
    assert invocation("self.method(:define_singleton_method).call(:method_added)").on_self?
    assert_not invocation("other.method(:define_singleton_method).call(:method_added)").on_self?
  end

  test "on_self? recognizes a local self alias and preserves the self of its assignment" do
    direct = processed_source("target = self; target.define_method(:process_action) {}").ast.children.last
    rebound = processed_source("target = self; other.instance_eval { target.send(:using, ReadOnly) }").ast.children.last

    assert RuboCop::Callbacksystems::Methods::ReflectiveCall.new(direct.send_node).on_self?
    assert_not RuboCop::Callbacksystems::Methods::ReflectiveCall.new(rebound.body).on_self?
  end

  test "receiver identifies the object that owns a bound method" do
    assert_nil invocation("method(:module_function).call").receiver
    assert_equal "owner", invocation("owner.method(:store).call(value)").receiver.source
    assert_equal "owner", invocation("owner.send(:store, value)").receiver.source
  end

  test "resolved_receiver follows a local alias and keeps the original receiver available" do
    ast = processed_source("target = Controller; target.define_method(:action) {}").ast
    target = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(ast.children.last.send_node)

    assert_equal "Controller", target.resolved_receiver.source
    assert_equal "target", target.receiver.source
  end

  test "method? matches the effective method and rejects an unresolved selector" do
    assert invocation("owner.public_send(:select, name)").method?(:where, :select)
    assert_not invocation("owner.public_send(name, value)").method?(:select)
  end

  test "operation reads direct and literal reflective selectors" do
    assert_equal :class_eval, invocation("owner.class_eval(code)").operation
    assert_equal :class_eval, invocation("owner.public_send('class_eval', code)").operation
    assert_nil invocation("owner.send(selector)").operation
    assert_nil invocation("owner.send").operation
    assert_nil invocation('owner.send("\xFF")').operation
  end

  test "operation resolves calls to bound methods with a literal selector" do
    assert_equal :module_function, invocation("method(:module_function).call").operation
    assert_equal :find, invocation("owner.public_method(:find)[key]").operation
    assert_equal :call, invocation("instance_method(:store).call").operation
  end

  test "operation composes reflective dispatch of a captured method" do
    root = processed_source(<<~RUBY).ast
      release = record.public_method(:publish)
      release.public_send(:call, ticket)
    RUBY
    call = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(root.children.last)

    assert_equal :publish, call.operation
    assert_equal "record", call.receiver.source
    assert_equal ":publish", call.operation_location.source
    assert_equal %w[ ticket ], call.arguments.map(&:source)
  end

  test "operation expands selectors in reflective calls and in bound method lookups" do
    assert_equal :fetch, invocation("owner.public_send(*[:fetch, :key])").operation
    assert_equal :fetch, invocation("owner.method(*[:fetch]).call(:key)").operation
    assert_equal :fetch, invocation("owner.send(*nil, *:fetch, :key)").operation
    assert_nil invocation("owner.send(*selector_and_arguments, :key)").operation
  end

  test "operation follows a local bound method through aliases without using reassigned values" do
    assert_equal :store, invocation(<<~RUBY).operation
      callback = owner.method(:store)
      alias_of_callback = callback
      alias_of_callback.call(value)
    RUBY

    assert_equal :call, invocation(<<~RUBY).operation
      callback = owner.method(:store)
      callback = unrelated
      callback.call(value)
    RUBY
  end

  test "operation_location points to the selector of direct and bound calls" do
    assert_equal "fetch", invocation("owner.fetch(:key)").operation_location.source
    assert_equal ":fetch", invocation("owner.send(*[:fetch, :key])").operation_location.source
    assert_equal ":fetch", invocation("owner.public_method(:fetch).call(:key)").operation_location.source
    assert_nil invocation("owner.send").operation_location
  end

  test "with_block? reads the block at the point of invocation" do
    assert invocation("owner.method(:select).call { |item| item.active? }").with_block?
    assert invocation("owner.public_send(:select, &predicate)").with_block?
    assert_not invocation("owner.public_send(:select, :name)").with_block?
  end

  test "could_call_on_self? reads reflective selectors and rejects a method bound to another receiver" do
    assert invocation("send(selector)").could_call_on_self?(:module_function, boundary: nil)
    assert_not invocation("send(:visibility)").could_call_on_self?(:module_function, boundary: nil)
    assert_not invocation("owner.method(:module_function).call").could_call_on_self?(:module_function, boundary: nil)
  end

  test "could_call_on_self? follows uncertain alternatives without using overwritten bindings" do
    candidate = invocation(<<~RUBY)
      callback = (provided || method(:module_function))
      callback.call
    RUBY

    overwritten = invocation(<<~RUBY)
      callback = method(:module_function)
      callback = method(:itself)
      callback.call
    RUBY

    assert candidate.could_call_on_self?(:module_function, boundary: nil)
    assert_not overwritten.could_call_on_self?(:module_function, boundary: nil)
  end

  test "could_call_on_self? handles a conditional assignment that reads the same local" do
    candidate = invocation(<<~RUBY)
      callback = method(:module_function)
      callback = callback if enabled?
      callback.call
    RUBY

    assert candidate.could_call_on_self?(:module_function, boundary: nil)
  end

  test "could_call_on_self? rejects a reflective call in a rebound self context" do
    rebound = processed_source("other.instance_eval { public_send(:module_function) }").ast
    call = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(rebound.body)

    assert_not call.could_call_on_self?(:module_function, boundary: nil)
  end

  test "possible_receivers_for finds a possible bound receiver" do
    candidate = invocation(<<~RUBY)
      install = debug? ? singleton_class.method(:define_method) : ->(*) {}
      install.call(:method_added)
    RUBY

    assert_equal [ :singleton_class ],
      candidate.possible_receivers_for(:define_method, boundary: nil).map(&:method_name)
    assert_empty candidate.possible_receivers_for(:define_singleton_method, boundary: nil)
  end

  test "selector_can_name? matches the literal parts of interpolated strings and symbols" do
    names = %i[ const_get const_set ]

    assert invocation(%q[owner.send("const_#{operation}")]).selector_can_name?(names)
    assert invocation(%q[owner.send(:"#{operation}_get")]).selector_can_name?(names)
    assert_not invocation(%q[owner.send("#{operation}_time")]).selector_can_name?(names)
    assert_not invocation(%q[owner.send(:"#{operation}=")]).selector_can_name?(names)
  end

  test "selector_can_name? compares Unicode selectors in the same encoding" do
    probe = invocation(%q[owner.send(:"é#{operation}")])

    assert probe.selector_can_name?([ :édition ])
    assert_not probe.selector_can_name?([ :précis ])
  end

  test "selector_can_name? retains selectors with no usable literal evidence" do
    names = %i[ const_get ]

    assert invocation("owner.send(selector)").selector_can_name?(names)
    assert invocation("owner.send(:const_get)").selector_can_name?(names)
    assert invocation("owner.method(:const_get).call(:Target)").selector_can_name?(names)
    assert invocation('owner.send("\xFF")').selector_can_name?(names)
    assert_not invocation("owner.send(:some_reader)").selector_can_name?(names)
  end

  test "selector_can_name? reads the argument of a direct method lookup" do
    lookup = invocation("owner.method(:const_get)")

    assert lookup.selector_can_name?([ :const_get ])
    assert_not lookup.selector_can_name?([ :const_set ])
  end

  test "selector_can_name? resolves stable local names and preserves mutable arguments" do
    root = processed_source(<<~RUBY).ast
      fixed = :unrelated
      stored = "unrelated"
      stored.replace(:archive.to_s)
      owner.send(fixed)
      owner.send(stored)
    RUBY
    fixed, mutable = root.children.last(2).map { RuboCop::Callbacksystems::Methods::ReflectiveCall.new(it) }

    assert_not fixed.selector_can_name?([ :archive ])
    assert fixed.selector_can_name?([ :unrelated ])
    assert mutable.selector_can_name?([ :archive ])
  end

  test "installed_name reads only a literal method name argument" do
    assert_equal :store, invocation("define_method(:store) {}").installed_name
    assert_equal :store, invocation("send(:define_method, 'store') {}").installed_name
    assert_nil invocation("define_method(dynamic_name) {}").installed_name
    assert_nil invocation("define_method").installed_name
  end

  test "first_argument refers to the dispatched call's first argument" do
    assert_equal "code", invocation("owner.send(:class_eval, code)").first_argument.source
  end

  test "arguments removes only the reflective selector" do
    assert_equal %w[ code context ], invocation("eval(code, context)").arguments.map(&:source)
    assert_equal %w[ code context ], invocation("send(:eval, code, context)").arguments.map(&:source)
    assert_equal [ ":price" ], invocation("method(:module_function).call(:price)").arguments.map(&:source)
  end

  test "arguments expands known reflective arguments and preserves an opaque leading splat" do
    assert_equal [ ":key" ], invocation("owner.__send__(:fetch, *[:key])").arguments.map(&:source)
    assert_equal [ ":key" ], invocation("owner.public_send(*[:fetch, :key])").arguments.map(&:source)
    assert_equal [ "*selector_and_arguments", ":key" ],
      invocation("owner.send(*selector_and_arguments, :key)").arguments.map(&:source)
    assert_empty invocation("owner.send").arguments
  end

  test "arguments expands literal splats in direct and bound calls" do
    assert_equal [ ":key", "*unknown" ], invocation("owner.fetch(*[:key], *unknown)").arguments.map(&:source)
    assert_equal [ ":key" ], invocation("owner.public_method(:fetch).call(*[:key])").arguments.map(&:source)
  end

  test "last_argument excludes the dispatch selector" do
    assert_nil invocation("owner.public_send(:errors)").last_argument
    assert_equal "value", invocation("owner.method(:add).call(:name, value)").last_argument.source
  end

  private
    def invocation(source)
      statement = Helpers.statements_in(processed_source(source).ast).last
      RuboCop::Callbacksystems::Methods::ReflectiveCall.new(Helpers.call_of(statement))
    end
end

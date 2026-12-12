require "test_helper"

class RuboCop::Callbacksystems::Execution::LocalValueTest < HelpersTestCase
  test "resolve_stable retains an immutable local value after other reads" do
    ast = processed_source("enabled = false; audit(enabled); save(validate: enabled)").ast
    value = ast.children.last.last_argument.children.first.value

    assert_predicate RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(value), :false_type?
  end

  test "resolve follows aliases to the assignment that reaches the use" do
    source = processed_source <<~RUBY
      name = :original
      captured = name
      name = :replacement
      deliver(captured)
    RUBY

    assert_equal :original, RuboCop::Callbacksystems::Execution::LocalValue.resolve(source.ast.children.last.first_argument).value
  end

  test "resolve_unmodified follows an alias only while its original value has no other use" do
    ast = processed_source(<<~RUBY).ast
      original = [ :ready? ]
      captured = original
      consume(captured)

      other = [ :ready? ]
      mutable = other
      other.clear
      consume(mutable)
    RUBY
    first, second = ast.each_node(:send).select { it.method?(:consume) }.map(&:first_argument)
    values = RuboCop::Callbacksystems::Execution::LocalValue

    assert_equal "[ :ready? ]", values.resolve_unmodified(first).source
    assert_nil values.resolve_unmodified(second)
  end

  test "resolve_unmodified checks local uses up to an invoked lambda rather than its definition" do
    results = [ "run.call\nselector.replace(replacement)", "selector.replace(replacement)\nrun.call" ].map do |tail|
      ast = processed_source(<<~RUBY).ast
        selector = "create!"
        run = -> { consume(selector) }
        #{tail}
      RUBY
      reference = ast.each_node(:send).find { it.method?(:consume) }.first_argument

      RuboCop::Callbacksystems::Execution::LocalValue.resolve_unmodified(reference)
    end

    assert_equal "create!", results.first.value
    assert_nil results.last
  end

  test "resolve_unmodified checks later uses when a deferred callable escapes" do
    ast = processed_source(<<~RUBY).ast
      selector = "create!"
      run = -> { consume(selector) }
      register(run)
      selector.replace(replacement)
    RUBY
    reference = ast.each_node(:send).find { it.method?(:consume) }.first_argument

    assert_nil RuboCop::Callbacksystems::Execution::LocalValue.resolve_unmodified(reference)
  end

  test "resolve_unmodified checks later uses when a block can defer the invocation" do
    ast = processed_source(<<~RUBY).ast
      selector = "create!"
      run = -> { consume(selector) }
      retain { run.call }
      selector.replace(replacement)
    RUBY
    reference = ast.each_node(:send).find { it.method?(:consume) }.first_argument

    assert_nil RuboCop::Callbacksystems::Execution::LocalValue.resolve_unmodified(reference)
  end

  test "resolve_unmodified checks later uses when a block captures the selector directly" do
    ast = processed_source(<<~RUBY).ast
      selector = "create!"
      retain { consume(selector) }
      selector.replace(replacement)
    RUBY
    reference = ast.each_node(:send).find { it.method?(:consume) }.first_argument

    assert_nil RuboCop::Callbacksystems::Execution::LocalValue.resolve_unmodified(reference)
  end

  test "resolve_unmodified observes a block argument before entering the block" do
    ast = processed_source(<<~RUBY).ast
      selector = "create!"
      register(consume(selector)) { deliver }
      selector.replace(replacement)
    RUBY
    reference = ast.each_node(:send).find { it.method?(:consume) }.first_argument

    assert_equal "create!", RuboCop::Callbacksystems::Execution::LocalValue.resolve_unmodified(reference).value
  end

  test "resolve_unmodified checks the whole loop when an outside value can change between calls" do
    ast = processed_source(<<~RUBY).ast
      selector = "create!"
      run = -> { consume(selector) }
      while pending?
        run.call if ready?
        selector.replace("count")
      end
    RUBY
    reference = ast.each_node(:send).find { it.method?(:consume) }.first_argument

    assert_nil RuboCop::Callbacksystems::Execution::LocalValue.resolve_unmodified(reference)
  end

  test "resolve_unmodified trusts a value initialized on each iteration until its first use" do
    ast = processed_source(<<~RUBY).ast
      while pending?
        selector = "create!"
        consume(selector)
        selector.replace("count")
      end
    RUBY
    reference = ast.each_node(:send).find { it.method?(:consume) }.first_argument

    assert_equal "create!", RuboCop::Callbacksystems::Execution::LocalValue.resolve_unmodified(reference).value
  end

  test "resolve_unmodified does not widen a rescue when retry belongs to a nested rescue" do
    ast = processed_source(<<~RUBY).ast
      selector = "create!"
      begin
        consume(selector)
      rescue RuntimeError
        begin
          deliver
        rescue ArgumentError
          retry
        end
        selector.replace("count")
      end
    RUBY
    reference = ast.each_node(:send).find { it.method?(:consume) }.first_argument

    assert_equal "create!", RuboCop::Callbacksystems::Execution::LocalValue.resolve_unmodified(reference).value
  end

  test "reassigned_value_of finds a parameter assignment at an implicit super" do
    method = processed_source("def check(name, **options); name = :other; super; end").ast
    values = RuboCop::Callbacksystems::Execution::LocalValue

    assert_equal :other, values.reassigned_value_of(method.first_argument, at: method.body.children.last).value
    assert_nil values.reassigned_value_of(method.arguments.children.last, at: method.body.children.last)
  end

  test "binding_block_of follows aliases to their first block parameter" do
    ast = processed_source("register { |proxy| local = proxy; use(local) }").ast
    reference = ast.body.children.last.first_argument

    assert_same ast, RuboCop::Callbacksystems::Execution::LocalValue.binding_block_of(reference)
    assert_nil RuboCop::Callbacksystems::Execution::LocalValue.binding_block_of(ast)
  end

  test "binding_block_of accepts an optional first parameter only when requested and the block has zero arity" do
    optional = processed_source("register { |proxy = nil| use(proxy) }").ast
    required = processed_source("register { |proxy = nil, required| use(proxy) }").ast
    values = RuboCop::Callbacksystems::Execution::LocalValue

    assert_nil values.binding_block_of(optional.body.first_argument)
    assert_same optional, values.binding_block_of(optional.body.first_argument, optional: true)
    assert_nil values.binding_block_of(required.body.first_argument, optional: true)
  end

  test "original_read_of finds the parameter read and preserves the mutation boundary" do
    body = method_body(<<~RUBY)
      def dispatch(option)
        captured = option
        inspect(captured)
        deliver(captured)
      end
    RUBY
    first, second = body.children.drop(1).map(&:first_argument)
    values = RuboCop::Callbacksystems::Execution::LocalValue

    assert_equal :option, values.original_read_of(second).name
    assert_equal :option, values.original_read_of(first, through: first).name
    assert_same second, values.original_read_of(second, through: second)
    assert_nil values.original_read_of(nil)
  end

  test "unmodified_expression rejects another use before the observation, including after an alias is assigned" do
    ast = processed_source(<<~RUBY).ast
      options = { where: "active = TRUE" }
      alias_options = options
      options.delete(:where)
      merge(alias_options)
    RUBY
    captured = ast.each_node(:lvar).first
    value = RuboCop::Callbacksystems::Execution::LocalValue.new(captured)

    assert_equal '{ where: "active = TRUE" }', value.unmodified_expression.source
    assert_nil value.unmodified_expression(through: ast.children.last)
  end

  test "expression accepts a preceding direct assignment and rejects a conditional write or rebinding" do
    source = processed_source <<~RUBY
      def work
        current = prior
        consume(current)
        later = nil if prepare?
        consume(later)
        entries.each { |current| consume(current) }
      end
    RUBY
    direct, conditional, shadowed = source.ast.each_node(:lvar).map do |local|
      RuboCop::Callbacksystems::Execution::LocalValue.new(local)
    end

    assert_equal "prior", direct.expression.source
    assert_nil conditional.expression
    assert_nil shadowed.expression
  end

  test "expression accepts a preceding block-local assignment in the same statement sequence" do
    ast = processed_source("entries.each { |entry| target = Model; consume(target) }").ast
    local = ast.each_node(:lvar).first
    value = RuboCop::Callbacksystems::Execution::LocalValue.new(local)

    assert_equal "Model", value.expression.source
  end

  test "expression follows a condition assignment into either branch" do
    source = processed_source <<~RUBY
      def handle
        if (value = lookup)
          accept(value)
        else
          reject(value)
        end
        finish(value)
      end
    RUBY

    values = source.ast.each_node(:lvar).map do |read|
      RuboCop::Callbacksystems::Execution::LocalValue.new(read).expression&.source
    end

    assert_equal [ "lookup", "lookup", nil ], values
  end

  test "expression can stay within the callable being analyzed" do
    ast = processed_source("first { target = Model; consume(target) }; second { target = Other }").ast
    callable = ast.children.first
    local = callable.each_descendant(:lvar).first
    value = RuboCop::Callbacksystems::Execution::LocalValue.new(local, within: callable.body)

    assert_equal "Model", value.expression.source
  end

  test "expression takes the last reaching assignment in a linear body" do
    ast = processed_source(<<~RUBY).ast
      state = earlier
      state = current
      consume(state)
      state = later
    RUBY
    value = RuboCop::Callbacksystems::Execution::LocalValue.new(ast.each_node(:lvar).first)

    assert_equal "current", value.expression.source
    assert_equal [ "current" ], value.possible_expressions.map(&:source)
  end

  test "expression leaves a parameter read in a bodyless method's defaults unresolved" do
    ast = processed_source("def example(value, fallback = value); end").ast
    value = RuboCop::Callbacksystems::Execution::LocalValue.new(ast.each_node(:lvar).first)

    assert_nil value.expression
    assert_empty value.possible_expressions
  end

  test "expression leaves a pattern binding unresolved after a simple assignment" do
    ast = processed_source(<<~RUBY).ast
      target = Order.new
      payload => { preview: target }
      consume(target)
    RUBY
    value = RuboCop::Callbacksystems::Execution::LocalValue.new(ast.each_node(:lvar).first)

    assert_nil value.expression
    assert_equal [ "Order.new" ], value.possible_expressions.map(&:source)
  end

  test "expression invalidates only local variables written by a regexp capture" do
    ast = processed_source(<<~RUBY).ast
      selector = :create!
      other = :count
      /(?<selector>preview)/ =~ "preview"
      inspect_selectors(selector, other)
    RUBY
    selector, other = ast.children.last.arguments
    values = RuboCop::Callbacksystems::Execution::LocalValue

    assert_nil values.resolve(selector)
    assert_equal :count, values.resolve(other).value
  end

  test "unobserved_since? checks intervening reads from the start of a parameter scope" do
    scope = processed_source("->(value) { edit(value); observe(value) }").ast
    first, last = scope.body.children.map(&:first_argument)
    earlier = RuboCop::Callbacksystems::Execution::LocalValue.new(first, within: scope)
    later = RuboCop::Callbacksystems::Execution::LocalValue.new(last, within: scope)

    assert earlier.unobserved_since?(scope, from: scope.source_range.begin_pos)
    assert_not later.unobserved_since?(scope, from: scope.source_range.begin_pos)
  end

  test "possible_expressions keeps candidate values when a conditional or loop prevents a linear read" do
    ast = processed_source(<<~RUBY).ast
      state = earlier
      while enabled?
        consume(state)
        state = updated
      end
      state = later
    RUBY
    value = RuboCop::Callbacksystems::Execution::LocalValue.new(ast.each_node(:lvar).first)

    assert_nil value.expression
    assert_equal %w[ earlier updated later ], value.possible_expressions.map(&:source)
  end

  test "possibly_assigned_before? includes conditional assignments but excludes later ones" do
    definition = processed_source("def register(options); options = {} if enabled?; super; later = 1; end").ast
    call = definition.body.each_child_node(:zsuper).first
    value = RuboCop::Callbacksystems::Execution::LocalValue

    assert value.new(call, name: :options).possibly_assigned_before?
    assert_not value.new(call, name: :later).possibly_assigned_before?
  end

  test "binding_call finds the nearest first block parameter and ignores other or reassigned names" do
    source = processed_source <<~RUBY
      def work(outside)
        consume(outside)
        records.find_each do |record, metadata|
          consume(record)
          consume(metadata)
          elsewhere.each do |record|
            consume(record)
          end
        end
        records.find_each do |changed|
          changed = other
          consume(changed)
        end
      end
    RUBY
    bindings = source.ast.each_node(:lvar).map do |local|
      RuboCop::Callbacksystems::Execution::LocalValue.new(local).binding_call&.method_name
    end

    assert_equal [ nil, :find_each, nil, :each, nil ], bindings
  end

  test "binding_block identifies a block parameter outside a method body" do
    ast = processed_source("module Fixture; [One, Two].each { |entry| consume(entry) }; end").ast
    local = ast.each_node(:lvar).first
    value = RuboCop::Callbacksystems::Execution::LocalValue.new(local)

    assert_equal :each, value.binding_block.method_name
  end

  test "binding_block includes an iterator that constitutes the entire file" do
    ast = processed_source("[One, Two].each { |target| consume(target) }").ast
    local = ast.each_node(:lvar).first
    value = RuboCop::Callbacksystems::Execution::LocalValue.new(local)

    assert_same ast, value.binding_block
  end

  test "binding_block ignores the inner parameter when reading its receiver or arguments" do
    ast = processed_source(<<~RUBY).ast
      entries.each do |entry|
        entry.each(entry) { |entry, second = entry| consume(entry) }
        entry.each { }
      end
    RUBY
    receiver, argument, default, yielded, empty_block_receiver = ast.each_node(:lvar).to_a
    nested = ast.body.children.first

    assert_same ast, RuboCop::Callbacksystems::Execution::LocalValue.new(receiver).binding_block
    assert_same ast, RuboCop::Callbacksystems::Execution::LocalValue.new(argument).binding_block
    assert_same nested, RuboCop::Callbacksystems::Execution::LocalValue.new(default).binding_block
    assert_same nested, RuboCop::Callbacksystems::Execution::LocalValue.new(yielded).binding_block
    assert_same ast, RuboCop::Callbacksystems::Execution::LocalValue.new(empty_block_receiver).binding_block
  end

  test "reads_parameter? follows a local alias before the parameter is reassigned" do
    method = processed_source(<<~RUBY).ast
      def validate(name)
        filter = name
        name = :other
        register(filter, name)
      end
    RUBY
    saved, reassigned = method.body.children.last.arguments
    parameter = method.first_argument

    assert RuboCop::Callbacksystems::Execution::LocalValue.new(saved).reads_parameter?(parameter)
    assert_not RuboCop::Callbacksystems::Execution::LocalValue.new(reassigned).reads_parameter?(parameter)
    assert_not RuboCop::Callbacksystems::Execution::LocalValue.new(nil).reads_parameter?(parameter)
  end

  test "reads_parameter? rejects a parameter with a conditional write or a shadowed name" do
    method = processed_source(<<~RUBY).ast
      def validate(name)
        names.each { |name| register(name) }
        name = :other if replace?
        register(name)
      end
    RUBY
    reads = method.each_descendant(:lvar).to_a

    assert reads.none? { RuboCop::Callbacksystems::Execution::LocalValue.new(it).reads_parameter?(method.first_argument) }
  end

  test "reads_untouched_parameter? requires a direct read without any other use of the parameter" do
    method = processed_source("def register(**options) = consume(**options)").ast
    read = method.body.each_descendant(:lvar).first
    values = RuboCop::Callbacksystems::Execution::LocalValue

    assert values.new(read).reads_untouched_parameter?(method.first_argument)
    assert_not values.new(method.body).reads_untouched_parameter?(method.first_argument)

    [ "options.clear", "options = {}" ].each do |change|
      modified = processed_source("def register(**options); #{change}; consume(**options); end").ast
      forwarded = modified.body.children.last.each_descendant(:lvar).first

      assert_not values.new(forwarded).reads_untouched_parameter?(modified.first_argument)
    end
  end
end

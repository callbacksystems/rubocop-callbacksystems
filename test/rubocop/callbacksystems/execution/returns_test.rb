require "test_helper"

class RuboCop::Callbacksystems::Execution::ReturnsTest < HelpersTestCase
  test "through retains a return in an assignment and discards later statements" do
    statements = processed_source("first; @result = (true && (return finish)); skipped").ast.child_nodes
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert_equal statements.take(2), returns.through(statements)
    assert_equal statements.take(1), returns.through(statements.take(1))
  end

  test "through_invocations stops after a lambda's guaranteed nonlocal return" do
    scope = method_body <<~RUBY
      def run
        stop = proc { return :early }
        visit = ->(item) { stop.call if item }
        [false, true, true].each(&visit)
      end
    RUBY
    invocations = RuboCop::Callbacksystems::Execution::LiteralArrayInvocation.at(scope.children.last)
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert_equal invocations.take(2), returns.through_invocations(invocations)
    assert_equal invocations.take(1), returns.through_invocations(invocations.take(1))
  end

  test "through_invocations can stop attached array blocks at break or return while respecting next" do
    source = "[false, true].each { |enabled| break unless enabled }"
    returns = RuboCop::Callbacksystems::Execution::Returns
    iterates = RuboCop::Callbacksystems::Execution::LiteralArrayInvocation

    %w[ break return next ].zip([ 1, 1, 2 ]).each do |jump, count|
      invocations = iterates.attached_to(processed_source(source.sub("break", jump)).ast)

      assert_equal count, returns.through_invocations(invocations, include_break: true).size
    end
  end

  test "through_invocations applies the ensure jump in place of the protected jump" do
    returns = RuboCop::Callbacksystems::Execution::Returns
    iterates = RuboCop::Callbacksystems::Execution::LiteralArrayInvocation
    source = "[false, true].each { |enabled| begin; next unless enabled; ensure; break unless enabled; end }"
    inverted = source.sub("next", "break").sub("ensure; break", "ensure; next")
    stops = iterates.attached_to(processed_source(source).ast)
    continues = iterates.attached_to(processed_source(inverted).ast)

    assert_equal 1, returns.through_invocations(stops, include_break: true).size
    assert_equal 2, returns.through_invocations(continues, include_break: true).size
  end

  test "guaranteed? requires a return on every reachable branch" do
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert returns.guaranteed?(processed_source("if enabled?; return :yes; else; return :no; end").ast)
    assert_not returns.guaranteed?(processed_source("return if enabled?").ast)
    assert_not returns.guaranteed?(processed_source("result = enabled?").ast)
  end

  test "guaranteed? leaves calls uncertain when the proc has escaped" do
    body = processed_source("step = proc { return }; publish(step); step.call").ast
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert_not returns.guaranteed?(body)
  end

  test "guaranteed? keeps only rescue expressions whose normal and handled paths exit" do
    sources = {
      "begin; return; rescue; return; end" => true,
      "begin; return; rescue; end" => false,
      "begin; work; rescue; return; else; return; end" => true,
      "begin; work; rescue; return; end" => false
    }

    sources.each do |source, exits|
      assert_equal exits, RuboCop::Callbacksystems::Execution::Returns.guaranteed?(processed_source(source).ast)
    end
  end

  test "guaranteed? and possible? use the effective return after ensure" do
    returns = RuboCop::Callbacksystems::Execution::Returns
    source = "guard = proc { begin; return; ensure; next; end }; guard.call"
    replaced = processed_source(source).ast
    preserved = processed_source(source.sub("ensure; next", "ensure; cleanup")).ast

    assert_not returns.guaranteed?(replaced)
    assert_not returns.possible?(replaced)
    assert returns.guaranteed?(preserved)
    assert returns.possible?(preserved)
  end

  test "guaranteed? follows a proc through a lambda unless the lambda can finish locally" do
    source = "guard = proc { return :abort }; run = -> { guard.call }; run.call"
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert returns.guaranteed?(processed_source(source).ast)
    assert_not returns.guaranteed?(processed_source(source.sub("guard.call", "return if skip?; guard.call")).ast)
    assert_not returns.guaranteed?(processed_source(source.sub("guard.call", "next if skip?; guard.call")).ast)
  end

  test "guaranteed? respects the receiver of a call or assignment using safe navigation" do
    returns = RuboCop::Callbacksystems::Execution::Returns
    source = "record&.count += (true && (return :early))"

    assert_not returns.guaranteed?(processed_source(source).ast)
    assert_not returns.guaranteed?(processed_source(source.sub("record", "nil")).ast)
    assert returns.guaranteed?(processed_source(source.sub("record", "false")).ast)
    assert returns.guaranteed?(processed_source("proc { return }&.call").ast)
  end

  test "guaranteed? accounts for returns in evaluated defaults and for incompatible calls" do
    source = "guard = proc { return }; task = ->(label = guard.call) {}; task.call"
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert returns.guaranteed?(processed_source(source).ast)
    assert_not returns.guaranteed?(processed_source(source.sub("task.call", "task.call(:provided)")).ast)
    assert_not returns.possible?(processed_source(source.sub("task.call", "task.call(:invalid, :extra)")).ast)
  end

  test "guaranteed? and possible? use known callable arguments for conditional nonlocal returns" do
    source = "stop = proc { |enabled:| return if enabled }; stop.call(enabled: true)"
    returns = RuboCop::Callbacksystems::Execution::Returns
    disabled = processed_source(source.sub("enabled: true", "enabled: false")).ast

    assert returns.guaranteed?(processed_source(source).ast)
    assert_not returns.guaranteed?(disabled)
    assert_not returns.possible?(disabled)
  end

  test "guaranteed? keeps a lambda's break from escaping its invocation" do
    body = processed_source(<<~RUBY).ast
      stop = proc { return :outer }
      task = -> do
        break :local if allowed?
        stop.call
      end
      task.call
    RUBY
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert_not returns.guaranteed?(body)
    assert returns.possible?(body)
    assert returns.guaranteed?(processed_source("break :local").ast, include_next: true)
  end

  test "guaranteed? checks attached array blocks for returns before other block exits" do
    returns = RuboCop::Callbacksystems::Execution::Returns
    source = "[false, true].each { |enabled| break unless enabled; return if enabled }"

    assert_not returns.guaranteed?(processed_source(source).ast)
    assert returns.guaranteed?(processed_source(source.sub("break", "next")).ast)
    assert_not returns.guaranteed?(processed_source("[false].each { |required:| return }").ast)
    assert_not returns.guaranteed?(processed_source("[].each { return }").ast)
    assert_not returns.guaranteed?(processed_source("[false].each { -> { break }.call }").ast)
  end

  test "prevents_fallthrough? distinguishes an abrupt cleanup from a rescue result" do
    returns = RuboCop::Callbacksystems::Execution::Returns
    protected_expression = "begin; result; ensure; raise Error; end"
    aborted = processed_source(protected_expression).ast
    recovered = processed_source("begin; #{protected_expression}; rescue Error; fallback; end").ast
    conditional = processed_source(protected_expression.sub("raise Error", "raise Error if enabled")).ast

    assert returns.prevents_fallthrough?(aborted)
    assert_not returns.prevents_fallthrough?(recovered)
    assert_not returns.prevents_fallthrough?(conditional)
  end

  test "possible? finds returns in unknown branches and stops at deferred callables" do
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert returns.possible?(processed_source("return if enabled?").ast)
    assert_not returns.possible?(processed_source("return if false; -> { return }").ast)
  end

  test "possible? follows a call to an escaped proc without promising its result" do
    body = processed_source("guard = proc { return }; observe(guard); guard.call").ast
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert returns.possible?(body)
    assert_not returns.guaranteed?(body)
    assert_empty returns.exits_in(body)
  end

  test "possible? follows reflective calls to a proc without counting a lambda's return" do
    source = "guard = proc { return }; guard.public_send(:call)"
    bound = "guard = proc { return }; run = guard.public_method(:call); run.call"
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert returns.possible?(processed_source(source).ast)
    assert returns.possible?(processed_source(bound).ast)
    assert_not returns.possible?(processed_source(source.sub("proc", "lambda")).ast)
  end

  test "statements_in follows a local proc invocation and deduplicates exits shared by two calls" do
    body = processed_source(<<~RUBY).ast
      step = proc { return :skipped if disabled? }
      step.call
      step.call
      -> { return :local }.call
      return :done
    RUBY
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert_equal [ "return :skipped", "return :done" ], returns.statements_in(body).map(&:source)
  end

  test "statements_in keeps next within the callable it targets" do
    body = processed_source(<<~RUBY).ast.body
      -> do
        items.each { next :skip }
        next (begin
          next :chosen
          fallback
        end)
        return :late
      end
    RUBY
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert_equal [ "next :chosen" ], returns.statements_in(body, include_next: true).map(&:source)
  end

  test "statements_in skips loops and lazy transformations whose bodies never run" do
    body = processed_source(<<~RUBY).ast
      until true
        return :unentered
      end
      [1].lazy.map { return :deferred }
      while enabled?
        return :possible
      end
      return :done
    RUBY
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert_equal [ "return :possible", "return :done" ], returns.statements_in(body).map(&:source)
  end

  test "exits_in preserves separate invocation paths for the same nonlocal return" do
    body = processed_source(<<~RUBY).ast
      guard = proc { return :abort if invalid? }
      run = -> { guard.call }
      run.call
      guard.call
    RUBY
    returns = RuboCop::Callbacksystems::Execution::Returns

    exits = returns.exits_in(body)

    assert_equal [ [ "run.call", "guard.call" ], [ "guard.call" ] ], exits.map { it.invocations.map(&:source) }
    assert_same exits.first.statement, exits.last.statement
  end

  test "exits_in stops at returns and nexts local to an invoked lambda" do
    body = processed_source(<<~RUBY).ast
      step = -> { return :local if early?; next :done }
      step.call
      proc {}.call
      return :outside
    RUBY
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert_equal [ "return :outside" ], returns.exits_in(body, include_next: true).map { it.statement.source }
  end

  test "exits_in treats redo in ensure as a restart in the scope that owns it" do
    body = processed_source("begin; return :abandoned; ensure; redo; end").ast
    returns = RuboCop::Callbacksystems::Execution::Returns

    assert_equal [ "redo" ], returns.exits_in(body, include_next: true).map { it.statement.source }
    assert_empty returns.exits_in(body)
  end
end

require "test_helper"

class RuboCop::Callbacksystems::Execution::ImmediateTest < ActiveSupport::TestCase
  include SourceParsing

  test "sends includes ordinary and safely navigated calls in the immediate execution" do
    execution = immediate_execution("account&.save!; notify; -> { queue }; 42")

    assert_equal %i[ save! account notify ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type includes calls in ordinary nested blocks" do
    execution = immediate_execution("wrapper { post users_url }")

    assert_equal %i[ wrapper post users_url ], execution.nodes_of_type(:send).map(&:method_name)
  end

  test "nodes_of_type excludes lexical definition bodies but includes inputs evaluated while they open" do
    execution = immediate_execution <<~RUBY
      begin
        def instance_method
          get users_url
        end
        def object.singleton_method
          post users_url
        end
        class Nested < parent_class
          put users_url
        end
        module Helpers
          patch users_url
        end
        class << object
          delete users_url
        end
      end
    RUBY

    assert_equal %i[ object parent_class object ], execution.nodes_of_type(:send).map(&:method_name)
  end

  test "nodes_of_type excludes calls inside deferred callables" do
    execution = immediate_execution <<~RUBY
      begin
        -> { get users_url }
        lambda { post users_url }
        proc { put users_url }
        Proc.new { patch users_url }
      end
    RUBY

    assert_empty execution.nodes_of_type(:send)
  end

  test "nodes_of_type excludes calls inside dynamically defined methods" do
    execution = immediate_execution <<~RUBY
      begin
        define_method(:read) { get users_url }
        object.define_singleton_method(:write) { post users_url }
        public_send(:define_method, :replace) { put users_url }
      end
    RUBY

    assert_equal %i[ define_method define_singleton_method object public_send ],
      execution.nodes_of_type(:send).map(&:method_name)
  end

  test "nodes_of_type includes arguments evaluated when a deferred callable is built" do
    execution = immediate_execution <<~RUBY
      proc(object.send(:callable_name)) { deferred.send(:later) }
    RUBY

    assert_equal %i[ send object ], execution.nodes_of_type(:send).map(&:method_name)
  end

  test "nodes_of_type accepts additional deferred blocks without entering their bodies" do
    source = processed_source("install(object.send(:method_name)) { deferred.send(:later) }")
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(source.ast, deferred_blocks: [ source.ast ])

    assert_equal %i[ send object ], execution.nodes_of_type(:send).map(&:method_name)
  end

  test "nodes_of_type only follows receivers that defined? needs to evaluate" do
    body = processed_source("defined?(factory.result(nested.lookup)); defined?(View.create!)").ast
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body)

    assert_equal %i[ nested factory ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type can skip a rescue else after the protected body exits" do
    body = processed_source("begin; return work; rescue; recover; else; unreachable; end").ast
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_conditions: true)

    assert_equal %i[ work recover ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type omits a safely navigated call and its block when the receiver is nil" do
    source = processed_source(<<~RUBY)
      record = nil
      record&.update(value)
      record&.update(value) { deferred }
      record&.count += amount
      false&.update(entered)
      unknown&.update(possible)
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(source.ast, follow_conditions: true)

    assert_equal %i[ update entered update unknown possible ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type can prune branches with a known condition" do
    source = processed_source("if enabled? then first else second end; false && skip; false || run")
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(source.ast, follow_conditions: true)

    assert_equal %i[ enabled? first second run ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type stops at a guaranteed return and retains its value and ensure" do
    body = method_body <<~RUBY
      def work
        begin
          return answer if true
          unreachable
        ensure
          finish
        end
        also_unreachable
      end
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_conditions: true)

    assert_equal %i[ answer finish ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type keeps the continuation of an unknown branch or a nested block" do
    body = method_body <<~RUBY
      def work
        perform { return first }
        return alternate if ready?
        continue
        (return last) if (true && (return result))
        unreachable
      end
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_conditions: true)

    assert_equal %i[ perform first ready? alternate continue result ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type can follow evaluated class bodies without entering their methods" do
    ast = processed_source(<<~RUBY).ast
      class Outer < superclass_for(Parent)
        register(Outer)
        module Nested
          install
          def setup = deferred
        end
      end
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(ast, class_bodies: true)

    assert_equal %i[ superclass_for register install ], execution.sends.map(&:method_name)
    assert_equal %w[ Outer Nested ], execution.nodes_of_type(:class, :module).map { it.identifier.const_name }
  end

  test "nodes_of_type does not confuse namespaced callable lookalikes with core callables" do
    execution = immediate_execution <<~RUBY
      begin
        Foo::Kernel.lambda { get users_url }
        Foo::Proc.new { post users_url }
      end
    RUBY

    assert_equal %i[ lambda get users_url new post users_url ], execution.nodes_of_type(:send).map(&:method_name)
  end

  test "nodes_of_type follows a proven callable after its inputs and stops at its local exit" do
    body = processed_source(<<~RUBY).ast
      task = ->(value) { process(value); next finish; unreachable }
      task.public_send(:call, input)
      after
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_callables: true)

    assert_equal %i[ public_send input process finish after ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type visits a reachable nested invocation once when its outer callable is reused" do
    body = processed_source(<<~RUBY).ast
      inner = -> { deliver }
      outer = -> { inner.call }
      outer.call
      outer.call
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_callables: true)

    assert_equal %i[ call call deliver call call ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type follows only branches allowed by the arguments of each callable invocation" do
    body = processed_source(<<~RUBY).ast
      run = ->(enabled) do
        notify = -> do
          enabled ? publish : skip
          enabled&.confirm
          until enabled
            wait
          end
        end
        notify.call
      end
      run.call(nil)
      run.call(true)
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_callables: true)

    assert_equal %i[ call call skip wait call call publish confirm ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type only follows entered literal array block instances" do
    body = processed_source(<<~RUBY).ast
      [].each { empty }
      [false].each { |enabled| skipped if enabled }
      [false, true].each do |enabled|
        next unless enabled
        entered
      end
      [false, true].each do |enabled|
        break unless enabled
        unreachable
      end
      after
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_callables: true)

    assert_equal %i[ each each each entered each after ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type stops eager lambda yields at a guaranteed nonlocal return" do
    body = method_body <<~RUBY
      def work
        stop = proc { return }
        task = ->(enabled) { enabled ? stop.call : unreachable }
        [true, false].each(&task)
      end
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_callables: true)

    assert_equal %i[ each call ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type leaves callable execution uncertain after the receiver escapes" do
    body = processed_source("task = -> { deliver }; keep(task); task.call").ast
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_callables: true)

    assert_equal %i[ keep call ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type does not enter a callable when an argument exits first" do
    body = method_body <<~RUBY
      def work
        task = ->(*inputs) { deliver }
        task.call((true && (return finish)), skipped_input)
      end
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_callables: true)

    assert_equal %i[ call finish ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type executes only unsupplied defaults in a visible callable" do
    body = processed_source(<<~RUBY).ast
      task = ->(label = position_default, key: keyword_default) { deliver }
      task.public_send(:call, supplied_label)
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_callables: true)

    assert_equal %i[ public_send supplied_label keyword_default deliver ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type stops before the callable body after a guaranteed return in a default" do
    body = method_body <<~RUBY
      def work
        stop = proc { return finish }
        task = ->(label = stop.call) { skipped }
        task.call
      end
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_callables: true)

    assert_equal %i[ call call finish ], execution.sends.map(&:method_name)
  end

  test "nodes_of_type is empty without a tree" do
    assert_empty RuboCop::Callbacksystems::Execution::Immediate.new(nil).nodes_of_type(:send)
  end

  test "definitions returns executed definitions separately without entering their bodies" do
    body = processed_source(<<~RUBY).ast
      if enabled?
        def installed
          def nested = invoke
        end
      end
      def target.publish = emit
      def skipped = unused if false
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_conditions: true)

    assert_equal %i[ installed publish ], execution.definitions.map(&:method_name)
    assert_equal %i[ enabled? target ], execution.sends.map(&:method_name)
    assert_empty execution.nodes_of_type(:def, :defs)
  end

  test "each returns an enumerator that yields the immediate nodes in source order" do
    execution = immediate_execution("wrapper { work }")

    assert_equal %w[ wrapper work ], execution.each.select(&:send_type?).map { it.method_name.to_s }
  end

  test "each_with_bindings yields each call with the frame that executed it" do
    body = processed_source(<<~RUBY).ast
      visit = ->(value) { record(value) }
      visit.call(false)
      [false, true].each { |value| record(value) }
      record(:outer)
    RUBY
    execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_callables: true)

    values = execution.each_with_bindings.filter_map do |node, bindings|
      if node.call_type? && node.method?(:record)
        RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(node.first_argument, bindings:).type
      end
    end

    assert_equal %i[ false false true sym ], values
  end

  private
    def immediate_execution(source)
      RuboCop::Callbacksystems::Execution::Immediate.new(processed_source(source).ast)
    end
end

# Expands known class-body helpers while preserving where their registrations take effect.
class RuboCop::Callbacksystems::Rails::Callbacks::HelperCalls
  def initialize(declarations, terminal_methods: [])
    @environment = Environment.new(declarations, terminal_methods, Set.new.compare_by_identity)
  end

  def entries_from(entry)
    Sequence.new(entry.site, environment:).at(entry.statement, frame: nil).entries
  end

  private
    Environment = Data.define(:declarations, :terminal_methods, :active)

    attr_reader :environment

    class Sequence
      def initialize(site, environment:)
        @site = site
        @environment = environment
      end

      def within(frame)
        if frame && active.add?(frame.scope)
          begin
            Replay.through(frame.statements) do |step|
              at(step.statement, frame:).with_condition(step.conditional)
            end.returning_from(frame)
          ensure
            active.delete(frame.scope)
          end
        else
          Replay::EMPTY
        end
      end

      def at(statement, frame:)
        guards = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.guarded_at(statement, target:, bindings: frame)
        Replay.through(guards) do |guarded|
          Statement.new(guarded, frame:, sequence: self).replay.with_condition(guarded.conditional)
        end
      end

      def installations_of(name)
        if name && terminal_methods.exclude?(name)
          installations.named(name).take_while do |entry|
            path = entry.statement.source_range.source_buffer.name
            !RuboCop::Callbacksystems::Rails::FrameworkMethods.source_path?(path)
          end.to_a
        else
          []
        end
      end

      def registration_of(guarded)
        Replay.new([ [ guarded, site ] ], Set.new, true)
      end

      private
        attr_reader :site, :environment
        delegate :declarations, :terminal_methods, :active, to: :environment, private: true

        def target
          @target ||= RuboCop::Callbacksystems::Rails::Callbacks::Declaration::Target.new(site.owner, declarations:)
        end

        def installations
          @installations ||= RuboCop::Callbacksystems::ClassStructure::SingletonInstallations.new \
            site.owner, declarations:, at: site.statement
        end
    end

    class Statement
      include RuboCop::Callbacksystems::Helpers

      def initialize(guarded, frame:, sequence:)
        @guarded = guarded
        @frame = frame
        @sequence = sequence
      end

      def replay
        if (target = frame&.exit_target_of(statement))
          Replay.new([], Set[target], false)
        elsif frame&.calls_block?(statement)
          sequence.within(frame.block_frame_for(statement))
        elsif frame&.calls_super?(statement)
          replay_super
        else
          through(installations)
        end
      end

      def through(helpers)
        if helpers.empty?
          sequence.registration_of(guarded)
        elsif (helper = helpers.first).candidate
          sequence.within(helper_frame(helper, super_chain: helpers.drop(1))).with_condition(!helper.certain)
        else
          Replay::EMPTY
        end
      end

      private
        attr_reader :guarded, :frame, :sequence
        delegate :declaration, to: :guarded, private: true
        delegate :statement, :invocation, to: :declaration, private: true

        def replay_super
          invocation = SuperInvocation.new(statement, frame:)
          if invocation.arguments
            resumed = guarded.with(declaration: declaration.with_invocation(invocation))
            self.class.new(resumed, frame:, sequence:).through(frame.super_chain)
          else
            Replay::EMPTY
          end
        end

        def helper_frame(helper, super_chain:)
          call = RuboCop::Callbacksystems::Execution::CallableInvocation.new \
            call_of(statement), dispatch: invocation, definition: helper.candidate,
            arguments: declaration.proxied_arguments
          Frame.new(call, outer: frame, passed_block:, super_chain:)
        end

        def passed_block
          BlockArgument.new(statement, dispatch: invocation)
        end

        def installations
          declaration.on_target? ? sequence.installations_of(invocation.operation) : []
        end
    end

    class Replay < Data.define(:entries, :exit_targets, :continues?)
      EMPTY = new([], Set.new, true)

      class << self
        def through(steps)
          steps.reduce(EMPTY) do |sequence, step|
            break sequence unless sequence.continues?

            sequence.followed_by(yield step)
          end
        end
      end

      def followed_by(later)
        reached = exit_targets.empty? ? later.entries : later.conditional_entries
        self.class.new(entries + reached, exit_targets | later.exit_targets, later.continues?)
      end

      def with_condition(conditional)
        conditional ? with(entries: conditional_entries, continues?: true) : self
      end

      def returning_from(frame)
        remaining = exit_targets - [ frame.call.object_id, frame.scope.object_id ]
        remaining == exit_targets ? self : with(exit_targets: remaining, continues?: true)
      end

      protected
        def conditional_entries
          entries.map { |guarded, site| [ guarded.with(conditional: true), site ] }
        end
    end

    class Frame
      include RuboCop::Callbacksystems::Helpers

      Step = Data.define(:statement, :conditional, :exits)

      attr_reader :invocation, :super_chain, :passed_block

      delegate :call, :callable, to: :invocation

      alias scope callable

      def initialize(invocation, outer:, passed_block: nil, break_target: nil, super_chain: [])
        @invocation = invocation
        @outer = outer
        @passed_block = passed_block
        @break_target = break_target
        @super_chain = super_chain
        @bindings = invocation.bindings_over(outer)
      end

      def statements
        conditional = false
        reachable_steps.map do |step|
          step.with(conditional: conditional || step.conditional).tap { conditional ||= step.exits }
        end
      end

      def value_of(node, through: nil)
        if block_test?(node) && !passed_block.presence.nil?
          RuboCop::AST::Node.new(passed_block.presence.to_s.to_sym)
        else
          bindings.value_of(node, through:)
        end
      end

      def calls_block?(node)
        passed_block && (node.yield_type? || invokes_block_parameter?(node))
      end

      def calls_super?(statement)
        scope.any_def_type? && call_of(statement).type?(:super, :zsuper)
      end

      def exit_target_of(jump)
        case jump.type
        when :break
          boundary = jump.each_ancestor.find { any_block_type?(it) || loop_type?(it) }
          break_target if boundary.equal?(scope)
        when :return
          boundary = RuboCop::Callbacksystems::Execution::CallableInvocation.return_scope_of(jump)
          boundary.object_id if boundary && !boundary.equal?(scope)
        end
      end

      def block_frame_for(statement)
        if (definition = passed_block.definition)
          passed = RuboCop::Callbacksystems::Execution::BlockInvocation.new(statement, definition:, bindings:)
          self.class.new(passed, outer:, break_target: passed_block.break_target)
        end
      end

      def forwarded_block_for(argument)
        reference = argument.children.first
        passed_block if reference.nil? || reads_block_parameter?(reference)
      end

      private
        attr_reader :outer, :bindings, :break_target

        def reachable_steps
          evaluations.slice_after { it.exits && !it.conditional }.first || []
        end

        def evaluations
          guaranteed = [ *invocation.guaranteed_defaults, invocation.body ]
          (invocation.expressions || []).flat_map do |expression|
            statements_in(expression).lazy.map do |statement|
              Step.new(statement, guaranteed.exclude?(expression), cutoff?(statement))
            end.slice_after(&:exits).first || []
          end
        end

        def cutoff?(statement)
          returns = RuboCop::Callbacksystems::Execution::Returns
          returns.guaranteed?(statement, bindings: self, include_next: !scope.any_def_type?) ||
            (passed_block && block_interrupts?(statement))
        end

        def block_interrupts?(statement)
          if calls_block?(statement)
            passed_block.interrupts?
          elsif (branches = RuboCop::Callbacksystems::Execution::ConditionalBranches.of(statement, bindings: self))
            block_interrupts?(branches.condition) || branches.to_a.all? do |branch|
              statements_in(branch).any? { block_interrupts?(it) }
            end
          end
        end

        def block_test?(node)
          passed_block && bare_send?(node) && node.method?(:block_given?) && node.arguments.empty? &&
            enclosing_method_of(node).equal?(scope)
        end

        def invokes_block_parameter?(node)
          call = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(node)
          call&.method?(*RuboCop::Callbacksystems::Methods::ReflectiveCall::METHOD_INVOCATIONS) &&
            reads_block_parameter?(call.receiver)
        end

        def reads_block_parameter?(node)
          node&.lvar_type? && RuboCop::Callbacksystems::Execution::LocalValue.new(node)
            .reads_parameter?(scope.arguments.children.find(&:blockarg_type?))
        end
    end

    class BlockArgument
      include RuboCop::Callbacksystems::Helpers

      def initialize(statement, dispatch:)
        @statement = statement
        @dispatch = dispatch
      end

      def interrupts?
        presence == false || guaranteed_jump?
      end

      def presence
        if forwarded
          forwarded.presence
        elsif reference
          true
        elsif !block_pass || empty_block_pass?(block_pass)
          false
        end
      end

      def reference
        definition || forwarded&.reference || symbolic_reference
      end

      def definition
        if any_block_type?(statement)
          statement
        else
          forwarded&.definition || literal_callable_of(block_pass)
        end
      end

      def break_target
        if any_block_type?(statement)
          call_of(statement).object_id
        else
          forwarded&.break_target
        end
      end

      private
        attr_reader :statement, :dispatch

        def forwarded
          dispatch.argument_bindings&.forwarded_block_for(block_pass) if block_pass
        end

        def block_pass
          argument = dispatch.last_argument
          argument if argument&.type?(:block_pass, :forwarded_args)
        end

        def symbolic_reference
          if block_pass
            node = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(block_pass.children.first)
            node if node&.sym_type?
          end
        end

        def guaranteed_jump?
          body = definition&.body
          if body && !definition.method?(:lambda)
            returns = RuboCop::Callbacksystems::Execution::Returns
            returns.guaranteed?(body, include_next: true) &&
              returns.statements_in(body, include_next: true).none?(&:next_type?)
          end
        end
    end

    class SuperInvocation < RuboCop::Callbacksystems::Methods::ReflectiveCall
      delegate :value_of, to: :frame

      def initialize(statement, frame:)
        super(call_of(statement), argument_bindings: self)
        @statement = statement
        @frame = frame
      end

      def operation
        frame.scope.method_name
      end

      def receiver
        nil
      end

      def operation_location
        node.loc.keyword
      end

      def arguments
        @arguments ||= with_passed_block(super_arguments)
      end

      def forwarded_block_for(argument)
        argument.equal?(@forwarded_block_pass) ? frame.passed_block : frame.forwarded_block_for(argument)
      end

      private
        attr_reader :frame, :statement

        def with_passed_block(values)
          if values && inherits_block?(values)
            @forwarded_block_pass = RuboCop::AST::Node.new(:block_pass, [])
            [ *values, @forwarded_block_pass ]
          else
            values
          end
        end

        def inherits_block?(values)
          block_available? && !block_replaced?(values)
        end

        def block_available?
          frame.passed_block && frame.passed_block.presence != false
        end

        def block_replaced?(values)
          any_block_type?(statement) || values.any?(&:block_pass_type?)
        end

        def super_arguments
          RuboCop::Callbacksystems::Execution::SuperArguments.new(node, invocation: frame.invocation, bindings: frame)
            .arguments
        end
    end
end

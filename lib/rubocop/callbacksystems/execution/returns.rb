# The exits from a sequence and the points after which it cannot continue.
module RuboCop::Callbacksystems::Execution::Returns
  extend self

  BLOCK_EXITS = %i[ next break redo ]
  Exit = Data.define(:statement, :invocations)

  def through(statements, include_next: false, bindings: nil)
    guarantee = Guarantee.for_sequence(include_next:, bindings:)
    through_first_exit(statements) { guarantee.exits?(it) }
  end

  def through_invocations(invocations, bindings: nil, include_break: false)
    if invocations.many?
      exit_types = include_break ? Guarantee::ITERATION_EXITS : Guarantee::RETURNS
      guarantee = Guarantee.new(exit_types:, bindings:)
      through_first_exit(invocations) { guarantee.invocation_exits?(it) }
    else
      invocations
    end
  end

  def guaranteed?(node, include_next: false, bindings: nil)
    Guarantee.for_sequence(include_next:, bindings:).exits?(node)
  end

  def prevents_fallthrough?(node)
    Guarantee.new(exit_types: Guarantee::ABRUPT_EXITS).exits?(node)
  end

  def possible?(node, bindings: nil)
    Search.new(node, include_next: false, possible_invocations: true, bindings:).exits.any?
  end

  def statements_in(body, include_next: false, bindings: nil)
    exits_in(body, include_next:, bindings:).map(&:statement).uniq(&:object_id)
  end

  def exits_in(body, include_next: false, bindings: nil)
    Search.new(body, include_next:, bindings:).exits
  end

  private
    def through_first_exit(entries, &exit)
      boundary = entries.index(&exit)
      boundary ? entries.take(boundary + 1) : entries
    end

    class Guarantee
      SEQUENCES = %i[ begin kwbegin lvasgn ivasgn cvasgn gvasgn casgn masgn op_asgn ]
      RETURNS = [ :return ]
      ITERATION_EXITS = RETURNS + [ :break ]
      BLOCK_JUMPS = RETURNS + BLOCK_EXITS
      ABRUPT_EXITS = BLOCK_JUMPS + [ :raise ]

      class << self
        def for_sequence(include_next:, bindings:)
          new(exit_types: include_next ? BLOCK_JUMPS : RETURNS, bindings:)
        end
      end

      def initialize(exit_types:, active: nil, bindings: nil, conditions: nil)
        @exit_types = exit_types
        @active = active || Set.new.compare_by_identity
        @bindings = bindings
        @conditions = conditions
      end

      def invocation_exits?(invocation)
        if invocation&.visible? && invocation.executable?
          callable = invocation.callable
          if invocation.expressions.any? && active.add?(callable)
            begin
              exits_from_body?(invocation)
            ensure
              active.delete(callable)
            end
          end
        end
      end

      def cleanup_exits?(cleanup)
        cleanup && cleanup_guarantee.exits?(cleanup)
      end

      def exits?(node)
        if (branches = RuboCop::Callbacksystems::Execution::ConditionalBranches.of(node, bindings:, conditions:))
          exits?(branches.condition) || exits_on_every_branch?(branches)
        elsif (navigation = RuboCop::Callbacksystems::Execution::SafeNavigation.of(node, bindings:))
          exits_from_navigation?(node, navigation:)
        elsif node.type?(:rescue, :ensure)
          exits_from_protected_expression?(node)
        elsif node.type?(*SEQUENCES)
          node.each_child_node.any? { exits?(it) }
        elsif node.type?(*exit_types)
          true
        else
          exits_from_invocation?(node)
        end
      end

      private
        attr_reader :exit_types, :active, :bindings, :conditions

        def exits_from_body?(invocation)
          frame = invocation.bindings_over(bindings)
          guaranteed = [ *invocation.guaranteed_defaults, invocation.body ].compact
          guarantee = invocation_guarantee(frame)
          guaranteed.any? { guarantee.exits?(it) } && invocation.expressions.none? do |expression|
            Search.new(expression, include_next: true, bindings: frame).exits.any? do |exit|
              invocation.consumes_exit?(exit.statement) && !(iteration_breaks? && exit.statement.break_type?)
            end
          end
        end

        def invocation_guarantee(frame)
          types = iteration_breaks? ? ITERATION_EXITS : RETURNS
          types += [ :raise ] if exit_types.include?(:raise)
          self.class.new(exit_types: types, active:, bindings: frame, conditions:)
        end

        def iteration_breaks?
          exit_types.include?(:break) && exit_types.exclude?(:next)
        end

        def cleanup_guarantee
          exit_types == ABRUPT_EXITS ? self : all_jumps
        end

        def all_jumps
          @all_jumps ||= self.class.new(exit_types: ABRUPT_EXITS, active:, bindings:, conditions:)
        end

        def exits_on_every_branch?(branches)
          branches.to_a.all? { it && exits?(it) }
        end

        def exits_from_navigation?(node, navigation:)
          navigation.guaranteed_inputs.any? { exits?(it) } || exits_from_invocation?(node)
        end

        def exits_from_invocation?(node)
          if exit_types.include?(:raise) && RuboCop::Callbacksystems::Execution::KernelRaise.new(node).certain?
            true
          elsif (invocations = RuboCop::Callbacksystems::Execution::LiteralArrayInvocation.attached_to(node))
            invocations.take_while { !break_possible_in?(it) }.any? { without_iteration_breaks.invocation_exits?(it) }
          else
            invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.of(node, bindings:)
            without_iteration_breaks.invocation_exits?(invocation)
          end
        end

        def break_possible_in?(invocation)
          frame = invocation.bindings_over(bindings)
          invocation.expressions&.any? do |expression|
            Search.new(expression, include_next: true, bindings: frame).exits.any? { it.statement.break_type? }
          end
        end

        def without_iteration_breaks
          iteration_breaks? ? nonlocal_guarantee : self
        end

        def nonlocal_guarantee
          @nonlocal_guarantee ||= self.class.new \
            exit_types: exit_types.excluding(:break), active:, bindings:, conditions:
        end

        def exits_from_protected_expression?(node)
          if node.ensure_type?
            cleanup = node.branch
            if cleanup_exits?(cleanup)
              exits?(cleanup)
            else
              node.children.compact.any? { exits?(it) }
            end
          else
            exits_from_rescue?(node)
          end
        end

        def exits_from_rescue?(node)
          normal = [ node.body, node.else_branch ].compact
          normal.any? { exits?(it) } && node.resbody_branches.all? { it.body && exits?(it.body) }
        end
    end

    class Search
      include RuboCop::Callbacksystems::Helpers

      def initialize(body, include_next:, invocations: [], possible_invocations: false, bindings: nil)
        @body = body
        @include_next = include_next
        @invocations = invocations
        @possible_invocations = possible_invocations
        @bindings = bindings
      end

      def exits
        execution.flat_map do |node|
          exits = exits_from(node)
          exits.any? && overridden_by_ensure?(node) ? [] : exits
        end
      end

      private
        attr_reader :body, :include_next, :invocations, :possible_invocations, :bindings

        def execution
          RuboCop::Callbacksystems::Execution::Immediate.new \
            body, deferred_blocks: lazy_blocks, follow_conditions: true, follow_next: include_next, bindings:
        end

        def lazy_blocks
          nodes_in(body, :begin, :kwbegin).flat_map do |sequence|
            sequence.child_nodes[0...-1].select { any_block_type?(it) }.flat_map do |statement|
              RuboCop::Callbacksystems::Execution::LazyEnumerators.new(statement).unconsumed_blocks
            end
          end
        end

        def exits_from(node)
          if exits_scope?(node)
            if node.each_child_node.none? { RuboCop::Callbacksystems::Execution::Returns.guaranteed?(it, include_next:, bindings:) }
              [ Exit.new(node, invocations.map(&:call)) ]
            else
              []
            end
          elsif (invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.of(node, bindings:))
            executable_exits(invocation)
          else
            passed_exits(node)
          end
        end

        def exits_scope?(node)
          if node.return_type?
            invocations.none? { it.consumes_return?(node) }
          else
            invocations.empty? && jump_exits_scope?(node)
          end
        end

        def jump_exits_scope?(node)
          if include_next && node.type?(*BLOCK_EXITS)
            node.each_ancestor.take_while { inside?(it, parent: body) }
              .none? { any_block_type?(it) || loop_type?(it) }
          end
        end

        def inside?(child, parent:)
          parent && (parent.equal?(child) || parent.source_range.contains?(child.source_range))
        end

        def executable_exits(invocation)
          if invocation.executable?
            invoked_exits(invocation) + passed_exits(invocation.call)
          else
            []
          end
        end

        def invoked_exits(invocation)
          observable = possible_invocations || invocation.visible?
          if observable && invocations.none? { it.call.equal?(invocation.call) }
            expressions = invocation.expressions || []
            frame = invocation.bindings_over(bindings)
            expressions.flat_map { exits_in_invocation(it, invocation:, bindings: frame).exits }
          else
            []
          end
        end

        def exits_in_invocation(body, invocation:, bindings:)
          self.class.new \
            body, include_next:, possible_invocations:, bindings:, invocations: [ *invocations, invocation ]
        end

        def passed_exits(node)
          if possible_invocations && node.call_type?
            invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
            passed_arguments_of(invocation).flat_map { exits_from_argument(it, at: node) }
          else
            []
          end
        end

        def passed_arguments_of(invocation)
          invocation.arguments.flat_map do |argument|
            if RuboCop::Callbacksystems::Hashes::KeywordOptions.bare_hash?(argument)
              keywords = RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats(argument)
              keywords.effective_elements.filter_map { it.value if it.pair_type? }
            else
              [ argument ]
            end
          end
        end

        def exits_from_argument(argument, at:)
          callable = literal_callable_of(argument)
          if callable
            invocation = PassedCallable.new(at, callable)
            defaults = RuboCop::Callbacksystems::Methods::ParameterDefaults.new(callable.argument_list)
              .evaluated_by(positional_count: nil)
            [ *defaults, callable.body ].compact.flat_map { exits_in_invocation(it, invocation:, bindings:).exits }
          else
            []
          end
        end

        def overridden_by_ensure?(visit)
          visit.each_ancestor(:ensure).take_while { inside?(it, parent: body) }.any? do |ensure_node|
            if inside?(visit, parent: ensure_node.children.first)
              conditions = RuboCop::Callbacksystems::Execution::GuardedConditions.new(visit, within: ensure_node)
              cleanup_exits?(ensure_node.branch, conditions:)
            end
          end
        end

        def cleanup_exits?(cleanup, conditions:)
          jump_guarantee.cleanup_exits?(cleanup) ||
            (!conditions.empty? && Guarantee.new(exit_types: Guarantee::ABRUPT_EXITS, bindings:, conditions:)
              .cleanup_exits?(cleanup))
        end

        def jump_guarantee
          @jump_guarantee ||= Guarantee.new(exit_types: Guarantee::ABRUPT_EXITS, bindings:)
        end

        class PassedCallable < Data.define(:call, :callable)
          def consumes_return?(statement)
            RuboCop::Callbacksystems::Execution::CallableInvocation.return_consumed?(statement, by: callable)
          end
        end
    end
end

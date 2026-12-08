# The nodes an expression can execute now, without entering a definition or a callable whose body runs later.
class RuboCop::Callbacksystems::Execution::Immediate
  include Enumerable

  Settings = Data.define \
    :deferred_blocks, :follow_conditions, :class_bodies, :follow_next, :follow_callables, :definitions, :bindings
  DEFAULT_SETTINGS = Settings.new \
    deferred_blocks: nil, follow_conditions: false, class_bodies: false, follow_next: false,
    follow_callables: false, definitions: false, bindings: nil

  def initialize(node, deferred_blocks: [], **options)
    @node = node
    @settings = DEFAULT_SETTINGS.with(deferred_blocks: Set.new.compare_by_identity.merge(deferred_blocks), **options)
  end

  def sends
    nodes_of_type(:send, :csend)
  end

  def nodes_of_type(*types)
    select { it.type?(*types) }
  end

  def definitions
    execution(settings.with(definitions: true)).filter_map { |node, _bindings| node if node.any_def_type? }
  end

  def each
    if block_given?
      each_with_bindings { |node, _bindings| yield node }
    else
      enum_for
    end
  end

  def each_with_bindings(&visit_node)
    if block_given?
      execution(settings).each(&visit_node)
    else
      enum_for(__method__)
    end
  end

  private
    attr_reader :node, :settings

    def execution(settings)
      Traversal.new([ node ], settings:, expanded_calls: Set.new)
    end

    # An iterative walk that keeps its cursor and pending nodes together with the shared boundary index.
    class Traversal
      include Enumerable
      include RuboCop::Callbacksystems::Helpers

      def initialize(expressions, settings:, expanded_calls:)
        @pending = expressions.reverse
        @settings = settings
        @expanded_calls = expanded_calls
      end

      def each
        until pending.empty?
          advance
          if current.is_a?(self.class)
            current.each { |node, frame| yield node, frame }
          elsif current
            visit { yield it, bindings }
          end
        end
      end

      private
        attr_reader :pending, :settings, :current, :expanded_calls
        delegate :deferred_blocks, :follow_conditions, :follow_next, :bindings, to: :settings, private: true

        def advance
          @current = pending.pop
        end

        def visit
          if (navigation = skipped_navigation)
            queue [ navigation.receiver ]
          elsif method_definition_block?(current)
            queue [ current.send_node ]
          elsif class_body?
            yield current
            queue [ *immediate_inputs_of(current), current.body ]
          elsif execution_boundary?
            visit_boundary { yield it }
          else
            yield current
            queue children_with_invocation
          end
        end

        def skipped_navigation
          if follow_conditions
            expression = any_block_type?(current) ? current.send_node : current
            navigation = RuboCop::Callbacksystems::Execution::SafeNavigation.of(expression, bindings:)
            navigation if navigation&.skipped?
          end
        end

        def queue(nodes)
          pending.concat(nodes.to_a.reverse)
        end

        def class_body?
          settings.class_bodies && current.type?(:class, :module, :sclass)
        end

        def execution_boundary?
          lexical_definition?(current) || deferred_callable_block?(current) || deferred_blocks.include?(current)
        end

        def visit_boundary
          yield current if settings.definitions && current.any_def_type?
          queue immediate_inputs_of(current)
        end

        def children_with_invocation
          if (attached = attached_invocations)
            [ current.send_node, *invocation_executions(attached) ]
          elsif (invocations = invocation_executions(visible_invocations)).any?
            reachable_with(invocations)
          else
            evaluated_children
          end
        end

        def attached_invocations
          if settings.follow_callables && (attached = RuboCop::Callbacksystems::Execution::LiteralArrayInvocation.attached_to(current))
            RuboCop::Callbacksystems::Execution::Returns.through_invocations \
              attached.select(&:executable?), bindings:, include_break: true
          end
        end

        def invocation_executions(invocations)
          invocations.filter_map do |invocation|
            frame = invocation.bindings_over(bindings)
            if expanded_calls.add?([ current.object_id, frame.cache_key ])
              callable_settings = settings.with(follow_conditions: true, follow_next: true, bindings: frame)
              self.class.new \
                invocation_expressions(invocation, bindings: frame), settings: callable_settings, expanded_calls:
            end
          end
        end

        def invocation_expressions(invocation, bindings:)
          defaults = invocation.guaranteed_defaults.to_set(&:object_id)
          expressions = invocation.expressions
          boundary = expressions.index do |expression|
            defaults.include?(expression.object_id) &&
              RuboCop::Callbacksystems::Execution::Returns.guaranteed?(expression, include_next: true, bindings:)
          end
          boundary ? expressions.take(boundary + 1) : expressions
        end

        def visible_invocations
          if settings.follow_callables
            invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.of(current, bindings:)
            candidates = invocation ? [ invocation ] :
              RuboCop::Callbacksystems::Execution::LiteralArrayInvocation.at(current).to_a
            visible = candidates.select { it.visible? && it.executable? }
            RuboCop::Callbacksystems::Execution::Returns.through_invocations(visible, bindings:)
          else
            []
          end
        end

        def reachable_with(invocations)
          inputs = evaluated_children.to_a
          exit_position = inputs.index { exits?(it) }
          exit_position ? inputs.take(exit_position + 1) : [ *inputs, *invocations ]
        end

        def evaluated_children
          if current.type?(:defined?)
            RuboCop::Callbacksystems::Execution::DefinedQuery.new(current.children.first).inputs
          elsif follow_conditions
            reachable_children
          else
            current.each_child_node
          end
        end

        def reachable_children
          if (branches = RuboCop::Callbacksystems::Execution::ConditionalBranches.of(current, bindings:))
            conditional_children(branches)
          elsif current.type?(:begin, :kwbegin)
            RuboCop::Callbacksystems::Execution::Returns.through \
              current.child_nodes, include_next: follow_next, bindings:
          elsif current.rescue_type?
            rescue_children
          elsif (condition = unentered_loop_condition)
            [ condition ]
          else
            current.each_child_node
          end
        end

        def conditional_children(branches)
          if exits?(branches.condition)
            [ branches.condition ]
          else
            [ branches.condition, *branches.to_a ]
          end
        end

        def exits?(expression)
          RuboCop::Callbacksystems::Execution::Returns.guaranteed?(expression, include_next: follow_next, bindings:)
        end

        def rescue_children
          if protected_body_exits?
            current.children[0...-1].compact
          else
            current.each_child_node
          end
        end

        def protected_body_exits?
          protected_body = current.body
          protected_body && exits?(protected_body)
        end

        def unentered_loop_condition
          if current.type?(:while, :until)
            condition = current.children.first
            value = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(condition, bindings:)
            condition if value.recursive_basic_literal? && value.falsey_literal? == current.while_type?
          end
        end
    end
end

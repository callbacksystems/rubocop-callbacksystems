# Finds direct invocations of a literal callable when it stays within visible local calls.
class RuboCop::Callbacksystems::Execution::LocalCallable
  include RuboCop::Callbacksystems::Helpers

  def initialize(block)
    @block = block
  end

  def arguments
    invocations&.map(&:first_argument)
  end

  def calls
    invocations&.map(&:call)&.uniq(&:object_id)
  end

  def visible_at?(call)
    uses = invocations || known_invocations(order: UsageOrder.new(call))
    uses&.any? { it.call.equal?(call) }
  end

  private
    attr_reader :block

    def invocations
      return @invocations if defined?(@invocations)

      @invocations = known_invocations
    end

    def known_invocations(order: nil)
      invocations_through(literal_receiver, order:) { invocations_of(it, order:) }
    end

    def invocations_through(expression, order:, &invocation_uses)
      assignment = expression.parent
      if assignment&.lvasgn_type?
        uses = reads_of(assignment).reject { order&.later?(it) }.map(&invocation_uses)
        uses.flatten(1) if uses.none?(&:nil?)
      else
        yield expression
      end
    end

    def reads_of(assignment)
      scope = local_variable_scope_of(assignment)
      nodes_in(scope, :lvar).select do |node|
        node.name == assignment.name && in_scope?(node, scope:)
      end
    end

    def in_scope?(node, scope:)
      local_variable_scope_of(node).equal?(scope) && !name_rebound_between?(node.name, node:, boundary: scope)
    end

    def literal_receiver
      block.each_ancestor.take_while do |ancestor|
        ancestor.type?(:begin, :kwbegin) && ancestor.children.one?
      end.last || block
    end

    def invocations_of(receiver, order:)
      if (invocation = direct_invocation_of(receiver, called_at: receiver.parent))
        [ invocation ]
      elsif lookup_on?(receiver)
        invocations_through(receiver.parent, order:) do |reference|
          if (invocation = direct_invocation_of(receiver, called_at: call_receiving(reference)))
            [ invocation ]
          end
        end
      elsif receiver.parent&.block_pass_type?
        yielded_invocations_of(receiver)
      end
    end

    def direct_invocation_of(receiver, called_at:)
      invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.of(called_at)
      invocation if invocation&.receiver.equal?(receiver) && invocation.callable.equal?(block)
    end

    def lookup_on?(receiver)
      RuboCop::Callbacksystems::Methods::ReflectiveCall.bound_method_lookup_of(receiver.parent)&.receiver.equal?(receiver)
    end

    def call_receiving(reference)
      call = reference.parent
      call if call&.call_type? && call.receiver.equal?(reference)
    end

    def yielded_invocations_of(receiver)
      invocations = RuboCop::Callbacksystems::Execution::LiteralArrayInvocation.at(receiver.parent.parent)
      invocations if invocations&.all? { it.callable.equal?(block) }
    end

    class UsageOrder
      include RuboCop::Callbacksystems::Helpers

      def initialize(call)
        @call = call
      end

      def later?(read)
        if once?
          enclosing_sequences.any? do |statement|
            statement.right_siblings.any? { it.source_range.contains?(read.source_range) }
          end
        end
      end

      private
        attr_reader :call

        def once?
          ancestors.none? { repeated_execution_scope?(it) }
        end

        def ancestors
          @ancestors ||= call.each_ancestor.take_while { !lexical_definition?(it) }
        end

        def enclosing_sequences
          [ call, *ancestors ].select { it.parent&.type?(:begin, :kwbegin) }
        end
    end
end

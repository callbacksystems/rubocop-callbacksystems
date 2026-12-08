# Calls to a block passed to an eager traversal of a Ruby array literal.
class RuboCop::Callbacksystems::Execution::LiteralArrayInvocation < RuboCop::Callbacksystems::Execution::CallableInvocation
  extend RuboCop::Callbacksystems::Helpers

  ITERATORS = %i[ each map collect select filter reject filter_map flat_map collect_concat ]

  attr_reader :receiver, :first_argument

  class << self
    def at(call)
      ArrayYields.new(call).passed if call&.call_type? && call.last_argument&.block_pass_type?
    end

    def attached_to(block)
      if any_block_type?(block)
        call = block.send_node
        ArrayYields.new(call).attached(block) if call.call_type? && call.receiver&.array_type?
      end
    end
  end

  def initialize(call, dispatch:, receiver:, first_argument:)
    super(call, dispatch:)
    @receiver = receiver
    @first_argument = first_argument
  end

  def arguments
    [ first_argument ]
  end

  def callable
    @callable ||= attached? ? receiver : literal_callable_of(receiver)
  end

  def visible?
    attached? || super
  end

  private
    def attached?
      receiver.equal?(call.parent)
    end

    class ArrayYields
      include RuboCop::Callbacksystems::Helpers

      def initialize(call)
        @call = call
      end

      def passed
        if dispatch&.arguments.to_a.one?
          receiver = call.last_argument.children.first
          invocations_for(receiver) if literal_callable_of(receiver)&.method?(:lambda)
        end
      end

      def attached(block)
        invocations_for(block) if dispatch && dispatch.arguments.empty?
      end

      private
        attr_reader :call

        def dispatch
          @dispatch ||= begin
            call_dispatch = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
            if call_dispatch.receiver&.array_type? && call_dispatch.method?(*ITERATORS)
              call_dispatch unless RuboCop::Callbacksystems::Methods::Refinements.new(call).possibly_active?
            end
          end
        end

        def invocations_for(receiver)
          elements = RuboCop::Callbacksystems::Execution::PositionalSplats.new(
            dispatch.receiver.children, through: call
          ).expanded
          if elements.none?(&:splat_type?)
            elements.map do |element|
              RuboCop::Callbacksystems::Execution::LiteralArrayInvocation.new \
                call, dispatch:, receiver:, first_argument: element
            end
          end
        end
    end
end

# A callback argument and the method or body it invokes. A symbol passed with `&` registers a Proc.
class RuboCop::Callbacksystems::Rails::Callbacks::Filter
  include RuboCop::Callbacksystems::Helpers

  def initialize(argument, attached: false, bindings: nil)
    @argument = argument
    @attached = attached
    @bindings = bindings
  end

  def identity
    symbolic_name || reference.object_id
  end

  def symbolic_name
    symbol_value_of(value) unless block_pass?
  end

  def value
    @value ||= RuboCop::Callbacksystems::Execution::LocalValue.resolve(expression) || argument
  end

  def reference
    forwarded_reference || literal_reference
  end

  def block?
    attached || block_pass?
  end

  private
    attr_reader :argument, :attached, :bindings

    def block_pass?
      argument&.block_pass_type?
    end

    def expression
      block_pass? ? argument.children.first : argument
    end

    def forwarded_reference
      if block_pass? && bindings.respond_to?(:forwarded_block_for)
        @forwarded_reference ||= bindings.forwarded_block_for(argument)&.reference
      end
    end

    def literal_reference
      attached || value&.sym_type? ? value : literal_callable_of(value)
    end
end

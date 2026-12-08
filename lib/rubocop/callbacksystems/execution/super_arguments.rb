# The arguments a known method call passes to the next implementation through super.
class RuboCop::Callbacksystems::Execution::SuperArguments
  attr_reader :argument_bindings

  class << self
    def possibly_supplied_by?(node, definition:)
      if node.zsuper_type?
        definition.arguments.children.any? { !it.type?(:blockarg, :kwnilarg) }
      else
        node.child_nodes.any? { !it.block_pass_type? }
      end
    end
  end

  def initialize(node, invocation:, bindings:)
    @node = node
    @invocation = invocation
    @argument_bindings = bindings
  end

  def arguments
    @arguments ||= node.zsuper_type? ? implicit_arguments : explicit_arguments
  end

  private
    attr_reader :node, :invocation

    def implicit_arguments
      if invocation
        if parameters_preserved?
          invocation.defaults.empty? ? invocation.forwarding_arguments : invocation.arguments_with_defaults
        end
      elsif (definition = node.each_ancestor(:any_def).first)
        [] unless self.class.possibly_supplied_by?(node, definition:)
      end
    end

    def parameters_preserved?
      parameters.reject(&:blockarg_type?).none? do |parameter|
        if parameter.respond_to?(:name) && parameter.name
          uses = RuboCop::Callbacksystems::Execution::ParameterUses.new(parameter, before: node)
          uses.possibly_reassigned? || (mutable_value?(parameter) && uses.to_a.any?)
        end
      end
    end

    def parameters
      invocation.callable.arguments.children
    end

    def mutable_value?(parameter)
      !invocation.value_of(parameter)&.type?(:sym, :int, :float, :rational, :complex, :boolean, :nil)
    end

    def explicit_arguments
      if (parts = forwarded_arguments.expand(node.child_nodes))
        RuboCop::Callbacksystems::Execution::PositionalSplats.new(parts, through: node, bindings: argument_bindings)
          .resolved
      end
    end

    def forwarded_arguments
      RuboCop::Callbacksystems::Execution::ForwardedArguments.new \
        invocation, through: node, bindings: argument_bindings
    end
end

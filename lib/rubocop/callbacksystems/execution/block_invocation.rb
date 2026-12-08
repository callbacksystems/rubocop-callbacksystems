# The arguments sent to a known block through yield or an explicit call.
class RuboCop::Callbacksystems::Execution::BlockInvocation < RuboCop::Callbacksystems::Execution::CallableInvocation
  attr_reader :argument_bindings

  class << self
    def arguments_at(statement, bindings:)
      if statement.yield_type?
        RuboCop::Callbacksystems::Execution::PositionalSplats.new(statement.child_nodes,
          through: statement, bindings:).expanded
      else
        RuboCop::Callbacksystems::Methods::ReflectiveCall.new(statement, argument_bindings: bindings).arguments
      end
    end
  end

  def initialize(statement, definition:, bindings:, arguments: nil)
    super(statement, dispatch: nil, definition:, arguments:)
    @argument_bindings = bindings
  end

  def arguments
    passed_arguments || self.class.arguments_at(call, bindings: argument_bindings)
  end

  def value_of(parameter)
    value = super
    if value&.lvar_type? && !value.equal?(parameter.default_value)
      RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(value, through: call, bindings: argument_bindings)
    else
      value
    end
  end
end

# References that could have exposed a method parameter's value before a later expression.
class RuboCop::Callbacksystems::Execution::ParameterUses
  include RuboCop::Callbacksystems::Helpers

  def initialize(parameter, before:)
    @parameter = parameter
    @before = before
  end

  def to_a
    nodes_in(definition.body, :lvar).select do |read|
      read.source_range.end_pos <= before.source_range.begin_pos && references?(read)
    end
  end

  def references?(read)
    if same_scope?(read)
      read.name == parameter.name && !name_rebound_between?(read.name, node: read, boundary: definition)
    end
  end

  def possibly_reassigned?
    if parameter.name
      RuboCop::Callbacksystems::Execution::LocalValue.new(before, name: parameter.name).possibly_assigned_before?
    end
  end

  def unconditional?(expression)
    RuboCop::Callbacksystems::Execution::Path.new(expression, within: definition.body).certain?
  end

  private
    attr_reader :parameter, :before

    def definition
      parameter.parent.parent
    end

    def same_scope?(read)
      read&.lvar_type? && local_variable_scope_of(read).equal?(definition)
    end
end

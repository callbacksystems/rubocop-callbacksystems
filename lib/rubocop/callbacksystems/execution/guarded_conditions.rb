# Truthiness of stable locals on the branch that reaches an expression.
class RuboCop::Callbacksystems::Execution::GuardedConditions
  include RuboCop::Callbacksystems::Helpers

  Guard = Data.define(:condition, :truthy)

  delegate :empty?, to: :guards

  def initialize(expression, within:)
    @expression = expression
    @within = within
  end

  def truthiness_of(condition)
    if condition.lvar_type? && (guard = guards.find { local_binding_of(it.condition) == local_binding_of(condition) })
      guard.truthy if local_writes_in(local_variable_scope_of(condition), name: condition.name).empty?
    end
  end

  private
    attr_reader :expression, :within

    def guards
      @guards ||= Enumerator.produce(expression, &:parent).take_while { it && !it.equal?(within) }
        .filter_map { guard_of(it) }
    end

    def guard_of(child)
      parent = child.parent
      if parent.if_type? && parent.condition.lvar_type?
        branches = RuboCop::Callbacksystems::Execution::ConditionalBranches.of(parent)
        truthy = branches.truthiness_of_branch(child)
        Guard.new(branches.condition, truthy) unless truthy.nil?
      end
    end

    def local_binding_of(read)
      scope = local_variable_scope_of(read)
      binding_block = read.each_ancestor.take_while { !it.equal?(scope) }.find { binds_name?(it, name: read.name) }
      [ read.name, scope.object_id, binding_block.object_id ]
    end

    def binds_name?(node, name:)
      any_block_type?(node) && node.argument_list.any? { it.respond_to?(:name) && it.name == name }
    end
end

# How an around callback can obtain the continuation supplied by Active Support.
class RuboCop::Callbacksystems::Rails::Callbacks::Continuation
  include RuboCop::Callbacksystems::Helpers

  def initialize(scope)
    @scope = scope
  end

  def parameter
    if any_block_type?(scope)
      scope.argument_list.second
    else
      scope.arguments.children.find(&:blockarg_type?)
    end
  end

  def accessible?
    variadic_block? ||
      scope.each_node(:yield, :super, :zsuper, :forwarded_args, :block_pass, :lvar, :send, :csend).any? do |node|
        continuation_access?(node)
      end
  end

  private
    attr_reader :scope

    def variadic_block?
      any_block_type?(scope) && scope.argument_list.any? { it.type?(:restarg, :mlhs) }
    end

    def continuation_access?(node)
      case node.type
      when :yield, :super, :zsuper, :forwarded_args then true
      when :block_pass then node.children.first.nil?
      when :lvar then node.name == parameter&.name
      else dynamic_scope_access?(node)
      end
    end

    def dynamic_scope_access?(node)
      RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
        .method?(:binding, *RuboCop::Callbacksystems::Methods::Macros::EVALUATORS)
    end
end

# Resolves a class or module receiver from its constant, its lexical self, or an explicit class evaluation.
class RuboCop::Callbacksystems::ClassStructure::ClassReceiver
  include RuboCop::Callbacksystems::Helpers

  def initialize(reference, at:, declarations:)
    @reference = reference
    @at = at
    @declarations = declarations
  end

  def name
    if reference&.const_type?
      declarations.resolved_name_of(reference) || unrooted_constant_name_of(reference)
    else
      definitions.first&.then { declarations.qualified_name_of(it) }
    end
  end

  def definitions
    if self_receiver?(reference)
      lexical_definitions
    else
      declarations.definitions_of(reference)
    end
  end

  def instance_definition_owners
    if evaluation && !evaluation.method?(*RuboCop::Callbacksystems::Methods::Macros::CLASS_EVALUATORS)
      []
    else
      definitions
    end
  end

  private
    attr_reader :reference, :at, :declarations

    def lexical_definitions
      if scope&.type?(:class, :module)
        [ scope ]
      elsif evaluation&.method?(*RuboCop::Callbacksystems::Methods::Macros::SELF_REBINDING)
        evaluated_definitions(evaluation)
      else
        []
      end
    end

    def scope
      @scope ||= (reference || at).each_ancestor.find do |ancestor|
        (lexical_definition?(ancestor) || any_block_type?(ancestor)) && inside_scope?(ancestor)
      end
    end

    def inside_scope?(ancestor)
      origin = reference || at
      inputs = any_block_type?(ancestor) ? [ ancestor.send_node ] : immediate_inputs_of(ancestor)
      inputs.none? { it.equal?(origin) || it.source_range.contains?(origin.source_range) }
    end

    def evaluation
      @evaluation ||= RuboCop::Callbacksystems::Methods::ReflectiveCall.new(scope.send_node) if any_block_type?(scope)
    end

    def evaluated_definitions(call)
      receiver = self.class.new(call.resolved_receiver, at: scope.send_node, declarations:)
      receiver.definitions.reject { customized_evaluator?(it, name: call.operation) }
    end

    def customized_evaluator?(owner, name:)
      RuboCop::Callbacksystems::ClassStructure::CoreMethodChanges.new(declarations).changes?(name) ||
        declarations.hierarchy_of(owner).any? { declarations.singleton_method_customized?(name, owner: it) }
    end
end

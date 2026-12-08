# Identifies calls that copy module methods individually or turn on copying for the following definitions.
class RuboCop::Callbacksystems::Methods::ModuleFunctions
  include RuboCop::Callbacksystems::Helpers

  SELECTOR = :module_function

  def initialize(owner, declarations: nil)
    @owner = owner
    @declarations = declarations
  end

  def definitions
    if aliases
      statements_in(owner.body).slice_before { resets_mode?(it) }.flat_map do |section|
        section.drop_while { !mode_changed_at?(it) }.flat_map { instance_method_definitions_in(it) }
      end
    else
      []
    end
  end

  def declaration?(statement)
    calls_in(statement).any?
  end

  private
    attr_reader :owner

    def aliases
      if owner&.module_type?
        @aliases ||= RuboCop::Callbacksystems::Methods::SingletonAliases.new(owner, declarations:)
      end
    end

    def declarations
      @declarations ||= RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    end

    def root
      owner.each_ancestor.to_a.last || owner
    end

    def resets_mode?(statement)
      if (name = visibility_modifier_of(statement))
        !customized_visibility?(name) && !RuboCop::Callbacksystems::Methods::Refinements.new(statement).possibly_active?
      end
    end

    def customized_visibility?(name)
      core_changes.changes?(name) || fragments.any? { declarations.singleton_method_customized?(name, owner: it) }
    end

    def core_changes
      @core_changes ||= RuboCop::Callbacksystems::ClassStructure::CoreMethodChanges.new(declarations)
    end

    def fragments
      @fragments ||= declarations.fragments_of(owner)
    end

    def mode_changed_at?(statement)
      calls_in(statement).any? { it.arguments.empty? }
    end

    def calls_in(statement)
      RuboCop::Callbacksystems::Execution::Immediate.new(statement).sends.filter_map do |call|
        invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
        invocation if names_at(call).any? { invocation.could_call_on_self?(it, boundary: statement.parent) }
      end
    end

    def names_at(call)
      aliases ? aliases.names_for(SELECTOR, before: call) : [ SELECTOR ]
    end
end

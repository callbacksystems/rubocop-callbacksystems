# Source evidence about a model's associations, primary key and default scopes.
class RuboCop::Callbacksystems::Rails::RecordModel
  include RuboCop::Callbacksystems::Helpers
  include RuboCop::Callbacksystems::Rails::ActiveRecordMethods
  include RuboCop::Callbacksystems::Rails::ClassNames

  MIXIN_HOOKS = {
    include: %i[ append_features included ],
    prepend: %i[ prepend_features prepended ],
    extend: %i[ extend_object extended ]
  }

  def initialize(reference, declarations:)
    @reference = reference
    @declarations = declarations
  end

  def name
    if hierarchy.any?
      declarations.resolved_name_of(reference) || unrooted_constant_name_of(reference)
    end
  end

  def associations
    @associations ||= statements.filter_map do |statement|
      call = call_of(statement)
      if call_on_self?(call) && ASSOCIATION_KINDS.key?(call.method_name)
        Association.new(call) if symbol_value_of(call.first_argument)
      end
    end.uniq(&:name)
  end

  def composite_key_size
    keys = statements.select { call_on_self?(it) && it.method?(:primary_key=) }.map(&:first_argument)
    if keys.one? && keys.first.array_type?
      keys.first.children.size
    end
  end

  def without_default_scope?
    return @without_default_scope if defined?(@without_default_scope)

    @without_default_scope = framework_parent? && fragments.none? { unknown_mixins?(it) } &&
      statements.none? { default_scope_registration?(it) } && hierarchy.none? { custom_defaults?(it) }
  end

  private
    attr_reader :reference, :declarations

    def hierarchy
      @hierarchy ||= declarations.active_record_hierarchy_of(reference)
        .take_while { !it.is_a?(RuboCop::AST::Node) || declarations.qualified_name_of(it) != ACTIVE_RECORD_BASE }
    end

    def statements
      @statements ||= RuboCop::Callbacksystems::Rails::Concern::Statements.new(fragments, declarations:).to_a
    end

    def fragments
      @fragments ||= hierarchy.flat_map { it.is_a?(RuboCop::AST::Node) ? declarations.fragments_of(it) : [ it ] }
    end

    def framework_parent?
      if hierarchy.last.is_a?(RuboCop::AST::Node)
        superclass = declarations.superclass_reference_of(hierarchy.last)
        framework_constant?(superclass, named: ACTIVE_RECORD_BASE, declarations:)
      end
    end

    def unknown_mixins?(fragment)
      statements_in(fragment.body).any? do |statement|
        if (invocation = mixin_invocation_of(statement))
          mixins = declarations.mixins_of(invocation)
          mixins.size != invocation.arguments.size || mixins.any? { unmodeled_hook?(it, invocation:) }
        else
          RuboCop::Callbacksystems::Execution::Immediate.new(statement).sends.any? do |call|
            mixin_invocation_of(call) && self_preserved_between?(call, boundary: statement)
          end
        end
      end
    end

    def unmodeled_hook?(mixin, invocation:)
      declarations.singleton_method_named?(mixin, MIXIN_HOOKS.fetch(invocation.operation))
    end

    def default_scope_registration?(statement)
      RuboCop::Callbacksystems::Execution::Immediate.new(statement).sends.any? do |registration|
        call_on_self?(registration) && %i[ default_scope default_scopes= ].include?(registration.method_name)
      end
    end

    def custom_defaults?(owner)
      !owner.is_a?(RuboCop::AST::Node) ||
        declarations.singleton_method_named?(owner, [ :default_scope, :default_scopes ])
    end

    class Association
      include RuboCop::Callbacksystems::Helpers
      include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

      def initialize(declaration)
        @declaration = declaration
      end

      def collection_writer?(selector)
        kind == :collection && [ "#{name}=", "#{name.to_s.singularize}_ids=" ].include?(selector.to_s)
      end

      def kind
        ASSOCIATION_KINDS.fetch(declaration.method_name)
      end

      def name
        declaration.first_argument.value
      end

      def class_name
        explicit_class_name || inferred_class_name
      end

      private
        attr_reader :declaration

        def explicit_class_name
          pair = hash_pairs_of(declaration).find { it.key.sym_type? && it.key.value == :class_name }
          pair.value.value if pair&.value&.str_type?
        end

        def inferred_class_name
          kind == :collection ? name.to_s.singularize.camelize : name.to_s.camelize
        end
    end
end

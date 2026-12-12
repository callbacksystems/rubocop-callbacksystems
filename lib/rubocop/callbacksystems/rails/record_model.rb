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

  def associations
    @associations ||= statements.filter_map do |statement|
      call = call_of(statement)
      if call_on_self?(call) && ASSOCIATION_KINDS.key?(call.method_name)
        Association.new(call) if symbol_value_of(call.first_argument)
      end
    end.uniq(&:name)
  end

  def associated_model_of(association)
    if (target = association.class_name)
      definitions = association_names(target).lazy.map { declarations.definitions_named(it) }.find(&:any?)
      definitions&.find(&:class_type?)&.identifier
    end
  end

  def enum_scope?(selector, include_deferred_unbound: true)
    enum_scopes.include?(selector.to_s) &&
      !declarations.singleton_method_customized?(selector, :enum, receiver: name, include_deferred_unbound:)
  end

  def name
    if hierarchy.any?
      declarations.resolved_name_of(reference) || unrooted_constant_name_of(reference)
    end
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

    def statements
      @statements ||= RuboCop::Callbacksystems::Rails::Concern::Statements.new(fragments, declarations:).to_a
    end

    def fragments
      @fragments ||= hierarchy.flat_map { it.is_a?(RuboCop::AST::Node) ? declarations.fragments_of(it) : [ it ] }
    end

    def hierarchy
      @hierarchy ||= declarations.active_record_hierarchy_of(reference)
        .take_while { !it.is_a?(RuboCop::AST::Node) || declarations.qualified_name_of(it) != ACTIVE_RECORD_BASE }
    end

    def association_names(target)
      if target.start_with?("::")
        [ target.delete_prefix("::") ]
      else
        namespace = name.to_s.split("::")
        namespace.length.downto(0).map { [ *namespace.take(it), target ].join("::") }
      end
    end

    def enum_scopes
      @enum_scopes ||= statements.flat_map do |statement|
        call = call_of(statement)
        if call_on_self?(call) && call.method?(:enum)
          EnumScopes.new(call, statements:, declarations:).names
        else
          []
        end
      end.to_set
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
        if kind != :attachment && fixed_target?
          if (target = option(:class_name))
            target.value if target.str_type?
          else
            inferred_class_name
          end
        end
      end

      private
        attr_reader :declaration

        def fixed_target?
          options.known?(:class_name) && options.known?(:through) && direct_target?
        end

        def options
          @options ||= RuboCop::Callbacksystems::Hashes::KeywordOptions.new(*declaration.arguments.select(&:hash_type?))
        end

        def direct_target?
          options.known?(:polymorphic) && [ :polymorphic, :through ].all? do |name|
            value = option(name)
            value.nil? || value.false_type? || value.nil_type?
          end
        end

        def option(name)
          options.option_for(name)&.value
        end

        def inferred_class_name
          kind == :collection ? name.to_s.singularize.camelize : name.to_s.camelize
        end
    end

    class EnumScopes
      include RuboCop::Callbacksystems::Helpers

      def initialize(call, statements:, declarations:)
        @call = call
        @statements = statements
        @declarations = declarations
        @options = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(call.arguments.third)
      end

      def names
        if scopes_enabled? && affixes_known?
          labels.flat_map do |label|
            name = [ affix(:prefix), label.value, affix(:suffix) ].compact.join("_")
            [ name, "not_#{name}" ]
          end
        else
          []
        end
      end

      private
        attr_reader :call, :statements, :declarations, :options

        def scopes_enabled?
          field_name && scope_option_enabled?
        end

        def field_name
          symbol_value_of(call.first_argument)
        end

        def scope_option_enabled?
          options.known?(:scopes) && (option(:scopes).nil? || option(:scopes).true_type?)
        end

        def option(name)
          options.option_for(name)&.value
        end

        def affixes_known?
          %i[ prefix suffix ].all? do |name|
            options.known?(name) && literal_affix?(option(name))
          end
        end

        def literal_affix?(node)
          node.nil? || node.type?(:str, :sym, :nil) || node.boolean_type?
        end

        def labels
          candidates = case values&.type
          when :hash then values.pairs.map(&:key)
          when :array then values.children
          else []
          end
          candidates.select { it.type?(:str, :sym) }
        end

        def values
          argument = call.arguments.second
          if argument&.const_type? && argument.namespace.nil?
            constant_value(argument.short_name)
          else
            argument
          end
        end

        def constant_value(name)
          owner = enclosing_class_or_module_of(call)
          assignments = statements.select do |statement|
            named_constant?(statement, name:) && enclosing_class_or_module_of(statement).equal?(owner)
          end
          if assignments.one? && declarations.precedes?(assignments.first, later: call)
            assignments.first.expression
          end
        end

        def named_constant?(statement, name:)
          statement.casgn_type? && statement.namespace.nil? && statement.name == name
        end

        def affix(name)
          node = option(name)
          if node&.true_type?
            field_name
          elsif node&.type?(:str, :sym)
            node.value
          end
        end
    end
end

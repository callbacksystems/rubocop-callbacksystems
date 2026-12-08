# Establishes which classes use the Rails validation lifecycle and assembles their validation callbacks.
class RuboCop::Callbacksystems::Rails::Validation::Model
  include RuboCop::Callbacksystems::Helpers
  include RuboCop::Callbacksystems::Rails::ClassNames

  VALIDATION_READER = :read_attribute_for_validation

  def initialize(definition, declarations:)
    @definition = definition
    @declarations = declarations
  end

  def validation
    return @validation if defined?(@validation)

    @validation = if active_record? || ancestors.any? { includes_validations?(it) }
      RuboCop::Callbacksystems::Rails::ModelValidation.new \
        ancestors, declarations:, class_chain:, active_record: active_record?
    end
  end

  def scalar_attribute?(name)
    if active_record? || active_model_attributes?
      Attribute.new(name, statements: attribute_statements).scalar? && !reader_of(name).customized?
    end
  end

  def default_attribute_reader?
    return @default_attribute_reader if defined?(@default_attribute_reader)

    @default_attribute_reader = !reader_of(VALIDATION_READER).customized?
  end

  private
    attr_reader :definition, :declarations

    def active_record?
      return @active_record if defined?(@active_record)

      @active_record = ancestors.any? do |owner|
        declarations.inherits_from?(owner, framework: [ ACTIVE_RECORD_BASE ], convention: APPLICATION_RECORD)
      end
    end

    def ancestors
      @ancestors ||= declarations.instance_owners_of(class_chain, reopenings: true)
    end

    def class_chain
      @class_chain ||= declarations.hierarchy_of(definition)
    end

    def includes_validations?(owner)
      owner_includes?(owner) { validation_module?(it) }
    end

    def owner_includes?(owner, &matching)
      statements_in(owner.body).any? do |statement|
        instance_mixin_invocation_of(statement)&.arguments&.any?(&matching)
      end
    end

    def validation_module?(argument)
      name = unrooted_constant_name_of(argument)
      ACTIVE_MODEL_VALIDATIONS.include?(name) && framework_constant?(argument, named: name, declarations:)
    end

    def active_model_attributes?
      ancestors.any? { owner_includes?(it) { framework_constant?(it, named: ACTIVE_MODEL_ATTRIBUTES, declarations:) } }
    end

    def attribute_statements
      @attribute_statements ||= RuboCop::Callbacksystems::Rails::Concern::Statements.new(ancestors, declarations:).to_a
        .uniq(&:object_id)
    end

    def reader_of(name)
      Reader.new(name, statements: application_statements)
    end

    def application_statements
      @application_statements ||= attribute_statements.reject do |statement|
        RuboCop::Callbacksystems::Rails::FrameworkMethods.source_path?(statement.source_range.source_buffer.name)
      end
    end

    # Membership validators treat arrays element by element. An explicit scalar declaration establishes that a reader
    # uses a scalar cast, provided the model does not replace the declaration or the reader.
    class Attribute
      include RuboCop::Callbacksystems::Helpers

      SCALAR_TYPES = %i[ boolean date datetime decimal float immutable_string integer string time ]
      DECLARATIONS = %i[ attribute serialize store store_accessor ]

      def initialize(name, statements:)
        @name = name
        @statements = statements
      end

      def scalar?
        declarations.one? && typed_scalar?(declarations.first)
      end

      private
        attr_reader :name, :statements

        def declarations
          @declarations ||= statements.filter_map do |statement|
            invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(statement)
            invocation if attribute_declaration?(invocation)
          end
        end

        def attribute_declaration?(invocation)
          invocation&.on_self? && invocation.method?(*DECLARATIONS) && names_attribute?(invocation)
        end

        def names_attribute?(invocation)
          arguments = invocation.method?(:store_accessor) ? invocation.arguments.drop(1) : invocation.arguments.take(1)
          arguments.any? { literal_method_name_of(it) == name }
        end

        def typed_scalar?(invocation)
          invocation.method?(:attribute) && SCALAR_TYPES.include?(symbol_value_of(invocation.arguments.second)) &&
            (invocation.arguments.size == 2 || only_default_option?(invocation.arguments.drop(2)))
        end

        def only_default_option?(arguments)
          options = arguments.first
          arguments.one? && options.hash_type? && options.children.all? do |element|
            element.pair_type? && symbol_value_of(element.key) == :default
          end
        end
    end

    class Reader
      include RuboCop::Callbacksystems::Helpers

      def initialize(name, statements:)
        @name = name
        @statements = statements
      end

      def customized?
        statements.any? do |statement|
          execution_of(statement).nodes_of_type(:def, :alias, :send, :csend).any? do |node|
            reader_at?(node) && self_preserved_between?(node, boundary: statement.parent)
          end
        end
      end

      private
        attr_reader :name, :statements

        def execution_of(statement)
          deferred = nodes_in(statement, :any_block).select { concern_class_methods_block?(it) }
          RuboCop::Callbacksystems::Execution::Immediate.new \
            statement, deferred_blocks: deferred, follow_conditions: true, definitions: true
        end

        def reader_at?(node)
          if node.def_type?
            node.method?(name)
          elsif (alias_name = method_alias_arguments_of(node)&.first)
            literal_method_name_of(alias_name) == name
          else
            invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(node)
            if invocation.on_self?
              installed_reader?(invocation)
            end
          end
        end

        def installed_reader?(invocation)
          if invocation.method?(:define_method)
            invocation.selector_can_name?([ name ], argument: invocation.first_argument)
          else
            names = installed_names_of(invocation)
            names.nil? || names.include?(name)
          end
        end

        def installed_names_of(invocation)
          if invocation.method?(:attr_reader, :attr_accessor)
            RuboCop::Callbacksystems::Methods::StatementDefinitions.accessor_names_of(invocation)
          elsif invocation.method?(*DELEGATE_MACROS)
            RuboCop::Callbacksystems::Methods::DelegateMacro.new(invocation).defined_method_names
          else
            []
          end
        end
    end
end

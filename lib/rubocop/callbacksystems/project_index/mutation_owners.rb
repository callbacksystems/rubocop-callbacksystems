# Resolves the possible receiver namespaces for an explicit method installation.
class RuboCop::Callbacksystems::ProjectIndex::MutationOwners
  include RuboCop::Callbacksystems::Helpers
  include RuboCop::Cop::ProjectIndexHelp

  def initialize(project_index)
    @project_index = project_index
    @callers_by_method = {}.compare_by_identity
  end

  def declared_name_for(reference)
    Namespace.new(resolve_constant_in_index(reference)).name(declared: true)
  end

  def callers_of(method)
    callers_by_method[method] ||= indexed_callers_of(method)
  end

  def indexes_mixins?(arguments)
    ancestry&.indexes_mixins?(arguments)
  end

  def indexes_superclass?(location)
    ancestry&.indexes_superclass?(location)
  end

  def names_for(receiver)
    case receiver&.type
    when :const then [ project_index && Namespace.new(resolve_constant_in_index(receiver)).name ]
    when :lvar then local_names_for(receiver)
    when :send, :csend then names_for(singleton_class_invocation_of(receiver)&.receiver)
    else [ nil ]
    end
  end

  private
    attr_reader :project_index, :callers_by_method

    def indexed_callers_of(method)
      method_name = method.method_name.to_s
      location = location_of(method)
      references_by_name.fetch(method_name, []).filter_map { Caller.new(it, location:).name }.uniq.presence || [ nil ]
    end

    def location_of(method)
      RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(method.loc.name)
    end

    def references_by_name
      @references_by_name ||= project_index.method_references.group_by { it.name.delete_suffix("()") }
    end

    def ancestry
      RuboCop::Callbacksystems::ProjectIndex::Ancestry.for(project_index) if project_index
    end

    def local_names_for(read)
      value = RuboCop::Callbacksystems::Execution::LocalValue.new(read)

      value.expression&.then { names_for(it) } || argument_names_for(value.binding_block)
    end

    def argument_names_for(block)
      expressions = argument_expressions_of(block)
      expressions ? expressions.flat_map { names_for(it) } : [ nil ]
    end

    def argument_expressions_of(block)
      if deferred_callable_block?(block)
        RuboCop::Callbacksystems::Execution::LocalCallable.new(block).arguments
      elsif block&.method?(:each) && block.receiver&.array_type?
        block.receiver.children
      end
    end

    class Caller
      def initialize(reference, location:)
        @reference = reference
        @location = location
      end

      def name
        receiver.attached_class.name if receiver.is_a?(Rubydex::SingletonClass) && calls_definition?
      end

      private
        attr_reader :reference, :location
        delegate :receiver, to: :reference, private: true

        def calls_definition?
          if (member = receiver.find_member("#{reference.name.delete_suffix("()")}()"))
            member.definitions.any? { it.name_location&.then { RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(it) == location } }
          end
        end
    end

    class Namespace
      def initialize(declaration)
        @origin = declaration
        @visited = Set.new
      end

      def name(declared: false)
        declaration = origin
        declaration = declaration.target while unvisited_alias?(declaration)
        declaration.name if namespace?(declaration, declared:)
      end

      private
        attr_reader :origin, :visited

        def unvisited_alias?(declaration)
          declaration.is_a?(Rubydex::ConstantAlias) && visited.add?(declaration.name)
        end

        def namespace?(declaration, declared:)
          if declared
            declaration.is_a?(Rubydex::Class) || declaration.is_a?(Rubydex::Module)
          else
            declaration.is_a?(Rubydex::Namespace)
          end
        end
    end
end

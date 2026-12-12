# Checks whether application code can change a call to a class object's method.
class RuboCop::Callbacksystems::ProjectIndex::ClassMethodDispatch
  extend RuboCop::Callbacksystems::ProjectIndex::Cache

  NATIVE_INITIALIZERS = %w[ Class Module ]

  def initialize(project_index)
    @project_index = project_index
    @customizations = {}
    @lookups = {}
    @initializers = {}
  end

  def uncertain?(name, receiver:, public_call: true, except: [], include_deferred_unbound: true)
    uncertain_dispatch?(Query.new(name:, receiver:, public_call:, except:, include_deferred_unbound:))
  end

  def constructor_customized?(receiver:, except: [])
    query = Query.new(name: :initialize, receiver:, public_call: false, except:)
    customized?(:new, receiver:, except:) ||
      initializers.fetch(query) { initializers[query] = initializer_customized?(query) }
  end

  def customized?(name, receiver:, public_call: true, except: [], include_deferred_unbound: true)
    query = Query.new(name:, receiver:, public_call:, except:, include_deferred_unbound:)
    customizations.fetch(query) { customizations[query] = application_dispatch?(query) }
  end

  private
    Lookup = Data.define(:namespaces, :owners)

    attr_reader :project_index, :customizations, :lookups, :initializers

    def uncertain_dispatch?(query)
      lookup_of(query.receiver).then do |lookup|
        !reflection.singleton_ancestry_known?(lookup.owners, except: query.except,
          include_deferred_unbound: query.include_deferred_unbound) ||
          query.possibly_changed_by?(mutations, owners: lookup.owners)
      end
    end

    def lookup_of(receiver)
      lookups[receiver] ||= begin
        ancestors = instance_ancestors_of(receiver)
        namespaces = (class_ancestors + ancestors.flat_map { it.singleton_class&.ancestors.to_a }).uniq
        Lookup.new(namespaces, (namespaces + ancestors).to_set(&:name))
      end
    end

    def instance_ancestors_of(receiver)
      declaration = project_index[receiver]
      case declaration
      when Rubydex::Class then declaration.ancestors.to_a
      when Rubydex::Module then [ declaration ]
      else project_index["Object"].ancestors.to_a
      end
    end

    def class_ancestors
      @class_ancestors ||= project_index["Class"].ancestors.to_a
    end

    def reflection
      RuboCop::Callbacksystems::ProjectIndex::Reflection.for(project_index)
    end

    def mutations
      RuboCop::Callbacksystems::ProjectIndex::MethodMutations.for(project_index)
    end

    def application_dispatch?(query)
      lookup_of(query.receiver).namespaces.any? { query.defined_in_application?(it) } || uncertain_dispatch?(query)
    end

    def initializer_customized?(query)
      ancestors = initializer_ancestors_of(query.receiver)
      ancestors.any? { query.defined_in_application?(it) } ||
        !reflection.instance_ancestry_known?(ancestors) ||
        query.possibly_changed_by?(mutations, owners: ancestors.to_set(&:name))
    end

    def initializer_ancestors_of(receiver)
      ancestors = instance_ancestors_of(receiver)
      last = ancestors.index { it.name == receiver } if NATIVE_INITIALIZERS.include?(receiver)
      last ? ancestors.take(last.succ) : ancestors
    end

    class Query < Data.define(:name, :receiver, :public_call, :except, :include_deferred_unbound)
      def initialize(name:, receiver:, public_call:, except:, include_deferred_unbound: true)
        super
      end

      def defined_in_application?(namespace)
        namespace.member("#{name}()")&.definitions&.any? do |definition|
          location = definition.location
          location.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX) &&
            except.none? { it.covers?(RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(location)) }
        end
      end

      def possibly_changed_by?(analysis, owners:)
        analysis.possibly_changes?(name, owners:, visibility: public_call, include_deferred_unbound:)
      end
    end
end

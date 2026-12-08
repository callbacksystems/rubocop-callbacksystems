# Applies visibility overrides from reopenings and higher-priority owners to an instance method.
class RuboCop::Callbacksystems::ClassStructure::InstanceVisibility
  include RuboCop::Callbacksystems::Helpers

  def initialize(definition, lookup:, position: nil, name: definition.method_name, alias_site: nil)
    @definition = definition
    @lookup = lookup
    @position = position
    @name = name
    @alias_site = alias_site
  end

  def public?
    if (level = levels_from(preceding_fragments).first)
      level == :public
    elsif !redefined_in_reopening?
      public_in_owner?
    end
  end

  private
    attr_reader :definition, :lookup, :position, :name, :alias_site

    def levels_from(fragments)
      fragments.lazy.filter_map do |fragment|
        RuboCop::Callbacksystems::ClassStructure::Visibility.for(fragment.body)
          .assignment_for(name, singleton: false)&.level
      end
    end

    def preceding_fragments
      position ? lookup.owners.take(position).flat_map { lookup.fragments_of(it).reverse } : []
    end

    def redefined_in_reopening?
      later_fragments.any? do |fragment|
        statements_in(fragment.body).any? do |statement|
          instance_method_definitions_in(statement).any? { it.method?(name) }
        end
      end
    end

    def later_fragments
      @later_fragments ||= if order_known?
        lookup.fragments_of(owner).drop_while { !it.equal?(owner) }.drop(1).reverse
      else
        lookup.fragments_of(owner).reject { it.equal?(owner) || lookup.precedes?(it, later: installation) }
      end
    end

    def order_known?
      lookup.fragment_order_known?(owner)
    end

    def owner
      @owner ||= enclosing_class_or_module_of(installation)
    end

    def installation
      alias_site&.statement || definition
    end

    def public_in_owner?
      levels = levels_from(later_fragments)
      if order_known?
        level = levels.first
        level ? level == :public : initially_public?
      else
        initially_public? && levels.all? { it == :public }
      end
    end

    def initially_public?
      if alias_site
        visibility = RuboCop::Callbacksystems::ClassStructure::Visibility.for(owner.body)
        assignment = visibility.assignment_for(name, singleton: false, span: installation.source_range.end_pos..)
        (assignment&.level || alias_site.level) == :public
      else
        public_method?(definition)
      end
    end
end

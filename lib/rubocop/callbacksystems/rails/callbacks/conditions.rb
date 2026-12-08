# The predicates Active Support evaluates before running a callback filter.
class RuboCop::Callbacksystems::Rails::Callbacks::Conditions
  include RuboCop::Callbacksystems::Rails::Callbacks

  class << self
    def references_in(groups, filter: nil)
      predicates = groups.values.flatten
      reachable = predicates.take_while { it.matches != false }
      reachable.filter_map(&:reference).tap do |references|
        references << filter if filter && reachable.size == predicates.size
      end
    end

    def merging_skip(groups, skip:)
      inverted = { if: skip.fetch(:unless), unless: skip.fetch(:if) }
      groups.merge(inverted) { |_, previous, added| previous + added.map(&:inverted) }
    end
  end

  def initialize(options, through: nil, leading: {}, option_contexts: {})
    @options = options
    @through = through
    @leading = leading
    @option_contexts = option_contexts
  end

  def references(filter: nil, skips: [])
    self.class.references_in(merged_groups(skips), filter:)
  end

  def reaches_filter?(skips: [])
    merged_groups(skips).values.flatten.none? { it.matches == false }
  end

  def known?
    CONDITION_OPTIONS.all? { options.known?(it) }
  end

  def groups
    @groups ||= CONDITION_OPTIONS.to_h { [ it, leading.fetch(it, []) + predicates_of(options.option_for(it)) ] }
  end

  def specified?
    CONDITION_OPTIONS.any? { options.option_for(it) }
  end

  private
    attr_reader :options, :through, :leading, :option_contexts

    def merged_groups(skips)
      skips.reduce(possible_groups) { |current, skip| self.class.merging_skip(current, skip: skip.groups) }
    end

    def possible_groups
      @possible_groups ||= groups.to_h do |name, predicates|
        predicates = leading.fetch(name, []) + possible_predicates_of(name) unless options.known?(name)
        [ name, predicates ]
      end
    end

    def possible_predicates_of(name)
      possible = options.effective_elements.find do |element|
        element.pair_type? && symbol_value_of(element.key) == name
      end
      if possible
        callback_condition_arguments_of(possible, through: context_of(possible))
          .map { Predicate.new(callback_reference_of(it), nil) }
      else
        []
      end
    end

    def context_of(option)
      option_contexts.fetch(option, through)
    end

    def predicates_of(option)
      if option
        context = context_of(option)
        arguments = callback_condition_arguments_of(option, through: context)
        arguments.zip(literal_callback_matches(option, through: context)).map do |argument, matches|
          Predicate.new(callback_reference_of(argument), matches)
        end
      else
        []
      end
    end

    class Predicate < Data.define(:reference, :matches)
      def inverted
        with(matches: matches.nil? ? nil : !matches)
      end
    end
end

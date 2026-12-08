# Contexts accepted by a validation and the point where Active Model excludes them from its callback chain.
class RuboCop::Callbacksystems::Rails::Validation::Contexts
  include RuboCop::Callbacksystems::Rails::Callbacks

  def initialize(options, through:, option_contexts: {})
    @options = options
    @through = through
    @option_contexts = option_contexts
  end

  def predicates
    if excludes_enabled_contexts?
      { unless: [ RuboCop::Callbacksystems::Rails::Callbacks::Conditions::Predicate.new(nil, false) ] }
    else
      {}
    end
  end

  def excludes_enabled_contexts?
    enabled = names_for(:on)
    excluded = names_for(:except_on)
    enabled.present? && excluded && (enabled - excluded).empty?
  end

  def disabled?
    if (option = options.option_for(:on))
      context = context_value_of(option)
      context.nil_type? || callback_option_members(context, through: boundary_of(option)).empty?
    end
  end

  private
    attr_reader :options, :through, :option_contexts

    def names_for(key)
      if (option = options.option_for(key))
        members = callback_option_members(context_value_of(option), through: boundary_of(option))
        members.map(&:value) if members.all? { it.type?(:sym, :str) }
      end
    end

    def context_value_of(option)
      callback_option_value_of(option, through: boundary_of(option))
    end

    def boundary_of(option)
      option_contexts.fetch(option, through)
    end
end

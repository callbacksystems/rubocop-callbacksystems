# The effective conditions and context of one validator in a validates declaration.
class RuboCop::Callbacksystems::Rails::Validation::NamedValidator
  attr_reader :name
  delegate :disabled?, to: :contexts

  def initialize(name, options:, through:)
    @name = name
    @contexts = RuboCop::Callbacksystems::Rails::Validation::Contexts.new(options, through:)
    @conditions = RuboCop::Callbacksystems::Rails::Callbacks::Conditions.new \
      options, through:, leading: contexts.predicates
  end

  def references
    disabled? ? [] : conditions.references
  end

  def reachable?
    !disabled? && conditions.reaches_filter?
  end

  private
    attr_reader :contexts, :conditions
end

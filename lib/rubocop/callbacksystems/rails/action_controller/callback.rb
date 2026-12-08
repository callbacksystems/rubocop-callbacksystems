# A Rails controller callback declaration and the filters registered by it.
class RuboCop::Callbacksystems::Rails::ActionController::Callback
  include RuboCop::Callbacksystems::Rails::ActionController
  include RuboCop::Callbacksystems::Rails::Callbacks

  def initialize(declaration)
    @declaration = declaration
  end

  def static_filters?
    filters.all?(&:reference)
  end

  def blocks
    if kind && !skipped?
      known_filters.map(&:reference).select { any_block_type?(it) }
    else
      []
    end
  end

  def kind
    if declaration.on_target?
      process_action_registration? ? configured_chain.last : CALLBACK_KINDS[invocation.operation]
    end
  end

  def process_action_registration?
    invocation&.method?(*REGISTRATION_METHODS) && configured_chain.first == PROCESS_ACTION
  end

  def skipped?
    invocation&.method?(SKIP_CALLBACK, *SKIP_CALLBACK_MACROS)
  end

  def known_filters
    filters.select(&:reference).tap do |readable|
      if any_block_type?(statement)
        readable << RuboCop::Callbacksystems::Rails::Callbacks::Filter.new(statement, attached: true)
      end
    end
  end

  private
    attr_reader :declaration
    delegate :invocation, :statement, to: :declaration, private: true

    def filters
      @filters ||= callback_filters_for(invocation, through: statement)
    end

    def configured_chain
      @configured_chain ||= callback_chain_of(invocation, through: statement)
    end
end

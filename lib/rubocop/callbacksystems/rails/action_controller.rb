# REST actions and callback macro names used by the controller and routing cops.
module RuboCop::Callbacksystems::Rails::ActionController
  RESOURCE_ACTION_VERBS = {
    index: %i[ get ],
    show: %i[ get ],
    new: %i[ get ],
    create: %i[ post ],
    edit: %i[ get ],
    update: %i[ patch put ],
    destroy: %i[ delete ]
  }
  RESOURCE_ACTIONS = RESOURCE_ACTION_VERBS.keys
  GET_ACTIONS = RESOURCE_ACTION_VERBS.select { |_action, verbs| verbs.include?(:get) }.keys
  COLLECTION_ACTIONS_BY_VERB = RESOURCE_ACTION_VERBS.slice(:index, :create)
    .to_h { |action, verbs| [ verbs.first, action ] }

  PROCESS_ACTION = :process_action
  CONDITION_ACTION_FILTERS = { if: :only, unless: :except }
  ACTION_FILTER_OPTIONS = CONDITION_ACTION_FILTERS.values
  REQUEST_STATE_READERS = %i[ session cookies flash params headers request response ]
  CALLBACK_PREFIXES = %i[ append prepend skip ]
  CALLBACK_KINDS = RuboCop::Callbacksystems::Rails::Callbacks::TIMINGS.each_with_object({}) do |timing, macros|
    name = :"#{timing}_action"
    macros[name] = timing
    CALLBACK_PREFIXES.each { macros[:"#{it}_#{name}"] = timing }
  end
  CALLBACK_MACROS = CALLBACK_KINDS.keys
  SKIP_CALLBACK_MACROS = CALLBACK_MACROS.select { it.start_with?("skip_") }
end

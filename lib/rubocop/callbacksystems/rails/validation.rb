# Names shared by Active Model validation declarations and callback analysis.
module RuboCop::Callbacksystems::Rails::Validation
  DECLARATIVE_VALIDATORS = %i[ validates validates! validates_with ]
  ERROR_ADDITIONS = %i[ add import merge! ]
  ERROR_MUTATIONS = ERROR_ADDITIONS + %i[ copy! clear delete ]
  OPTIONS = %i[ allow_blank allow_nil except_on on strict ] |
    RuboCop::Callbacksystems::Rails::Callbacks::CONDITION_OPTIONS
end

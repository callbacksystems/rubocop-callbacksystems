# Ruby macros used by the class body and method definition readers.
module RuboCop::Callbacksystems::Methods::Macros
  INSTANCE_MIXINS = %i[ include prepend ]
  MIXINS = INSTANCE_MIXINS + [ :extend ]
  EXTENSION_HOOK = :extend_object
  MIXIN_HOOKS = [ :append_features, :prepend_features, EXTENSION_HOOK ]
  MIXIN_OPERATIONS = MIXINS | MIXIN_HOOKS
  SINGLETON_DEFINITION = :define_singleton_method
  DYNAMIC_DEFINITIONS = [ :define_method, SINGLETON_DEFINITION ]
  ACCESSORS = %i[ attr_reader attr_writer attr_accessor ]
  CLASS_EVALUATORS = %i[ class_eval class_exec module_eval module_exec ]
  SELF_REBINDING = %i[ instance_eval instance_exec ] + CLASS_EVALUATORS
  REFLECTIVE_DISPATCH = %i[ send __send__ public_send ]
  BOUND_METHOD_LOOKUPS = %i[ method public_method singleton_method ]
  UNBOUND_METHOD_LOOKUPS = %i[ instance_method public_instance_method ]
  EVALUATORS = SELF_REBINDING + [ :eval ]
  METHOD_INSTALLATION = DYNAMIC_DEFINITIONS + [ :alias_method ]
  METHOD_REMOVAL = %i[ remove_method undef_method remove_possible_method ]
  METHOD_VISIBILITY = %i[ private protected public private_class_method public_class_method ]
  LEGACY_KEYWORD_FORWARDING = :ruby2_keywords
  NAMED_METHOD_CHANGES = METHOD_REMOVAL.index_with(:removal).merge(METHOD_VISIBILITY.index_with(:visibility))
  METHOD_CHANGES = METHOD_INSTALLATION.index_with(:installation).merge(NAMED_METHOD_CHANGES)
end

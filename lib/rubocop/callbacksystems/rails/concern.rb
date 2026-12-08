# Names ActiveSupport::Concern uses to register methods and inclusion hooks.
module RuboCop::Callbacksystems::Rails::Concern
  NAME = "ActiveSupport::Concern"
  CLASS_METHODS = :class_methods
  CLASS_METHODS_DISPATCH = [ CLASS_METHODS, :const_defined?, :const_get, :const_set ]
  CLASS_METHODS_MODULE = "ClassMethods"
  CLASS_METHODS_EVALUATOR = :module_eval
  MODULE_FACTORY = :new
  INCLUDED = :included
  INSTANCE_BLOCKS = [ INCLUDED, :prepended ]
  DEFINITION_BLOCKS = INSTANCE_BLOCKS + [ CLASS_METHODS ]
end

# The class-body statement that caused a concern hook to run, with the mixins applied at that point.
class RuboCop::Callbacksystems::Rails::Concern::Statements::Site < Data.define(:statement, :mixins)
  def owner
    RuboCop::Callbacksystems::Helpers.enclosing_class_or_module_of(statement)
  end
end

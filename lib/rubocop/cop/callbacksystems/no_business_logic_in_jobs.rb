# A job owns scheduling and delivery policy. A model method owns which records qualify and how they change.
#
# @example
#   # bad
#   def perform
#     Order.where(status: :pending).find_each(&:close)
#   end
#
#   # good
#   def perform
#     Order.pending_closures.find_each(&:close)
#   end
class RuboCop::Cop::Callbacksystems::NoBusinessLogicInJobs < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  MESSAGE = "Move this query or state change to a named operation on the model."

  BUSINESS_METHODS = RuboCop::Callbacksystems::Rails::ActiveRecordMethods::WRITES |
    RuboCop::Callbacksystems::Rails::ActiveRecordMethods::FILTER_METHODS |
    RuboCop::Callbacksystems::Rails::ActiveRecordMethods::JOIN_METHODS |
    RuboCop::Callbacksystems::Rails::ActiveRecordMethods::CTE_METHODS |
    RuboCop::Callbacksystems::Rails::ActiveRecordMethods::ASSOCIATION_WRITES

  def on_def(node)
    if node.method?(:perform) && job_method?(node)
      records.calls_in(node.body, methods: BUSINESS_METHODS).each { add_offense(it.loc.selector, message: MESSAGE) }
    end
  end

  private
    def job_method?(node)
      owner = enclosing_class_or_module_of(node)

      if declarations.inherits_from? \
        owner, framework: [ RuboCop::Callbacksystems::Rails::ClassNames::ACTIVE_JOB_BASE ], convention: RuboCop::Callbacksystems::Rails::ClassNames::APPLICATION_JOB
        statements_in(owner.body).any? { instance_method_definitions_in(it).any? { it.equal?(node) } }
      end
    end
end

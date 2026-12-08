# The model owns a write that intentionally skips callbacks or validations.
#
# @example
#   # bad
#   Order.where(status: :pending).update_all(status: :closed)
#
#   # good
#   Order.close_pending
class RuboCop::Cop::Callbacksystems::NoLowLevelPersistenceInControllers < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis
  include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

  MESSAGE = "Put this low-level write behind an operation on the model."
  CANDIDATE_METHODS = LOW_LEVEL_WRITES | SAVE_METHODS | BATCH_ITERATORS
  RESTRICT_ON_SEND = CANDIDATE_METHODS | RuboCop::Callbacksystems::Methods::ReflectiveCall::REFLECTIVE_INVOCATIONS

  def on_new_investigation
    super
    @callback_blocks_by_owner = {}.compare_by_identity
  end

  def on_send(node)
    invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
    if CANDIDATE_METHODS.include?(invocation.operation) && controller_execution?(node)
      report Write.new(node, records:, invocation:)
    end
  end

  alias on_csend on_send

  private
    attr_reader :callback_blocks_by_owner

    def controller_execution?(node)
      owner = enclosing_class_or_module_of(node)
      if controller_owner?(owner)
        enclosing_method_of(node) || node.each_ancestor(:any_block).any? { callback_blocks_in(owner).include?(it) }
      end
    end

    def callback_blocks_in(owner)
      callback_blocks_by_owner[owner] ||= controller_hierarchy.callback_sites_using(owner)
        .each_with_object(Set.new.compare_by_identity) do |site, blocks|
          blocks.merge(RuboCop::Callbacksystems::Rails::ActionController::Callback.new(site.declaration).blocks)
        end
    end

    class Write
      include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

      def initialize(node, records:, invocation:)
        @node = node
        @records = records
        @invocation = invocation
      end

      def offense
        if low_level_write?
          RuboCop::Callbacksystems::Offense.new(node.loc.selector, MESSAGE)
        end
      end

      private
        attr_reader :node, :records, :invocation

        def low_level_write?
          records.batch_write_of(invocation, methods: LOW_LEVEL_WRITES) ||
            (records.active_record_receiver?(invocation.receiver) && bypass?)
        end

        def bypass?
          LOW_LEVEL_WRITES.include?(invocation.operation) || (invocation.method?(*SAVE_METHODS) && skips_validation?)
        end

        def skips_validation?
          argument = invocation.first_argument
          if argument&.hash_type?
            options = RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats(argument, through: node)
            options.option_for(:validate)&.then do |pair|
              RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(pair.value, through: node).false_type?
            end
          end
        end
    end
end

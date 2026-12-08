# Queries in a stream callback run for every delivered message. Keep subscription-time queries and per-message work
# distinct so the cost and revocation behavior stay visible.
#
# @example
#   # bad
#   stream_from stream do |message|
#     transmit(message) if Account.find(account_id).active?
#   end
#
#   # good - check the account while establishing the subscription
#   stream_from(stream) if Account.find(account_id).active?
class RuboCop::Cop::Callbacksystems::NoRepeatedQueriesInStreamCallbacks < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  MESSAGE = "This database query runs for every stream message. Review the subscription and revocation design."

  def on_send(node)
    report_each Delivery.new(node, records:, declarations:)
  end

  alias on_block on_send
  alias on_numblock on_block
  alias on_itblock on_block

  private
    class Delivery
      include RuboCop::Callbacksystems::Helpers

      def initialize(node, records:, declarations:)
        @node = node
        @records = records
        @declarations = declarations
      end

      def each_offense
        if stream_registration? && callback
          delivery_queries.map { location_of(it) }.uniq.each do |location|
            yield RuboCop::Callbacksystems::Offense.new(location, MESSAGE)
          end
        end
      end

      private
        attr_reader :node, :records, :declarations

        def stream_registration?
          stream_call.on_self? && stream_call.method?(:stream_from, :stream_for) && cable_channel?
        end

        def stream_call
          @stream_call ||= RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call_of(node))
        end

        def cable_channel?
          declarations.inherits_from? \
            owner,
            framework: [ RuboCop::Callbacksystems::Rails::ClassNames::ACTION_CABLE_CHANNEL_BASE ],
            convention: RuboCop::Callbacksystems::Rails::ClassNames::APPLICATION_CABLE_CHANNEL
        end

        def owner
          @owner ||= enclosing_class_or_module_of(node)
        end

        def callback
          @callback ||= any_block_type?(node) ? attached_callback : literal_callable_of(argument) || bound_callback
        end

        def attached_callback
          node unless argument
        end

        def argument
          candidate = stream_call.arguments.second
          value = RuboCop::Callbacksystems::Execution::LocalValue.resolve(candidate) || candidate
          fallback_to_block?(value) ? stream_call.last_argument.then { it if it.block_pass_type? } : value
        end

        def fallback_to_block?(candidate)
          candidate&.hash_type? || candidate&.falsey_literal?
        end

        def bound_callback
          instance_methods.definitions[bound_method_name] if instance_context? && bound_method_name
        end

        def instance_context?
          scope = enclosing_method_of(node)
          scope && direct_instance_method?(scope) && self_preserved_between?(node, boundary: scope)
        end

        def bound_method_name
          @bound_method_name ||= begin
            lookup = RuboCop::Callbacksystems::Methods::ReflectiveCall.bound_method_lookup_of(callback_reference)
            RuboCop::Callbacksystems::Methods::ReflectiveCall.selector_of(lookup.first_argument) if lookup&.on_self?
          end
        end

        def callback_reference
          reference = argument
          reference&.block_pass_type? ? reference.children.first : reference
        end

        def instance_methods
          lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new \
            declarations.hierarchy_of(owner), declarations: declarations
          RuboCop::Callbacksystems::ClassStructure::InstanceMethods.new(lookup)
        end

        def delivery_queries
          expressions.flat_map do |expression|
            records.queries_in \
              expression, discarded_result: expression.equal?(callback.body), follow_next: block_callback?
          end
        end

        def expressions
          RuboCop::Callbacksystems::Execution::Returns.through \
            [ *default_values, callback.body ].compact, include_next: block_callback?
        end

        def default_values
          RuboCop::Callbacksystems::Methods::ParameterDefaults.new(default_parameters).evaluated_by(positional_count: 1)
        end

        def default_parameters
          single_positional_argument? ? parameters : parameters.select(&:kwoptarg_type?)
        end

        def single_positional_argument?
          callback.any_def_type? || callback.method?(:lambda)
        end

        def parameters
          callback.any_def_type? ? callback.arguments.children : callback.argument_list
        end

        def block_callback?
          !callback.any_def_type?
        end

        def location_of(query)
          if query.source_range.source_buffer.equal?(node.source_range.source_buffer)
            query.loc.selector
          else
            callback_reference.source_range
          end
        end
    end
end

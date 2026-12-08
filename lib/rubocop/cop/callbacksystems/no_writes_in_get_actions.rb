# Keeps GET actions free of writes and enqueued side effects. HTTP promises a
# GET changes nothing, and browsers, crawlers and link previews act on that
# promise by prefetching, retrying and replaying it, so a write in `show` runs
# as many times as the page is opened and by clients that never meant to act.
# Only applies to index, show, new, and edit in controller classes. Follows readable controller helpers and statically
# configured callbacks, including from a base controller, and direct writes in model class methods.
#
# @example
#   # bad - GET action persists a change
#   class MessagesController < ApplicationController
#     def show
#       @message = Message.find(params[:id])
#       @message.update!(read_at: Time.current)
#     end
#   end
#
#   # bad - GET action enqueues a side effect
#   class MessagesController < ApplicationController
#     def show
#       ReadReceiptJob.perform_later(params[:id])
#     end
#   end
#
#   # good - the write moves behind a non-GET action
#   class Messages::ReadingsController < ApplicationController
#     def create
#       Message.find(params[:message_id]).update!(read_at: Time.current)
#     end
#   end
#
class RuboCop::Cop::Callbacksystems::NoWritesInGetActions < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  def on_class(controller)
    if controller_hierarchy.includes_class?(controller)
      report_each ControllerActions.new(controller, records:, controller_hierarchy:)
    end
  end

  private
    class ControllerActions
      def initialize(controller, records:, controller_hierarchy:)
        @controller = controller
        @records = records
        @controller_hierarchy = controller_hierarchy
      end

      def each_offense
        findings.group_by(&:location).each do |location, at_location|
          yield RuboCop::Callbacksystems::Offense.new(location, at_location.map(&:message).uniq.join(" "))
        end
      end

      private
        attr_reader :controller, :records, :controller_hierarchy

        def findings
          controller_hierarchy.public_get_actions_from(controller).flat_map do |action|
            GetAction.new(action, controller:, records:, controller_hierarchy:).new_findings
          end
        end
    end

    class GetAction
      include RuboCop::Callbacksystems::Helpers

      MESSAGE = "`%<action>s` serves GET requests, so it must not call `%<method>s`. Move the write behind a non-GET " \
        "action."
      WRITE_METHODS = RuboCop::Callbacksystems::Rails::ActiveRecordMethods::WRITES |
        RuboCop::Callbacksystems::Rails::DispatchMethods::IMMEDIATE |
        RuboCop::Callbacksystems::Rails::DispatchMethods::DEFERRED_WITH_BANG
      EXECUTION_OPTIONS = { follow_conditions: true, class_bodies: true, follow_callables: true }

      Finding = Data.define(:location, :message, :target)

      def initialize(action, controller:, records:, controller_hierarchy:)
        @action = action
        @controller = controller
        @records = records
        @controller_hierarchy = controller_hierarchy
      end

      def new_findings
        if applicable?
          previous = previous_findings
          findings.reject { previous.include?(it) }.map { it.with(location: location_for(it)) }
        else
          []
        end
      end

      def findings
        (helper_writes.action_runs? ? direct_writes : []).tap do |found|
          helper_writes.each { found << it }
        end
      end

      private
        attr_reader :action, :controller, :records, :controller_hierarchy
        delegate :definition, to: :action, private: true

        def applicable?
          inherited? || enclosing_class_or_module_of(action.declaration).equal?(controller)
        end

        def inherited?
          !controller_hierarchy.owns_method?(action.declaration, in_controller: controller)
        end

        def previous_findings
          if inherited? && (inherited_action = parent_action)
            self.class.new(inherited_action, controller: parent_controller, records:, controller_hierarchy:)
              .findings.to_set
          else
            Set.new
          end
        end

        def parent_action
          controller_hierarchy.public_get_actions_from(parent_controller).find do |candidate|
            candidate.name == action.name && candidate.definition.equal?(definition)
          end
        end

        def parent_controller
          controller_hierarchy.class_chain_from(controller).second
        end

        def helper_writes
          @helper_writes ||= HelperWrites.new(action, controller:, records:, controller_hierarchy:) do |call|
            write_operation_of(call)
          end
        end

        def write_operation_of(call)
          if (invocation = call.invocation)
            if writes_at?(call, invocation:)
              invocation.operation
            else
              records.batch_write_of(invocation)
            end
          end
        end

        def writes_at?(call, invocation:)
          if invocation.method?(:insert)
            receiver = call.resolved_receiver
            records.active_record_receiver?(receiver) || records.connection_receiver?(receiver)
          elsif write_name?(invocation.operation)
            !RequestStateReceiver.new(invocation.receiver, bindings: call.bindings).request_state? &&
              !collection_edit?(call)
          else
            records.association_write?(call.node, invocation:)
          end
        end

        def write_name?(name)
          WRITE_METHODS.include?(name) || name&.end_with?(RuboCop::Callbacksystems::Rails::DispatchMethods::DEFERRED_SUFFIX)
        end

        def collection_edit?(call)
          if %i[ delete update ].include?(call.invocation.operation)
            receiver = call.resolved_receiver
            receiver&.type?(:array, :hash) || records.array_receiver?(receiver)
          end
        end

        def direct_writes
          CalledBody.at_entry(definition).calls.filter_map do |call|
            if (operation = write_operation_of(call))
              Finding.new(call.node.source_range, message_for(operation), call.node.source_range)
            end
          end
        end

        def message_for(operation)
          format(MESSAGE, action: action.name, method: operation)
        end

        def location_for(finding)
          if local_range?(finding.location)
            finding.location
          elsif !inherited?
            action.dispatch.alias_site ? action.declaration.source_range : definition.loc.name
          elsif local_range?(finding.target)
            finding.target
          else
            controller.identifier.source_range
          end
        end

        def local_range?(range)
          range.source_buffer.equal?(controller.source_range.source_buffer)
        end

        class CalledBody
          attr_reader :scope

          class << self
            def at_entry(scope)
              if scope.any_def_type?
                from_invocation RuboCop::Callbacksystems::Execution::CallableInvocation.new \
                  scope, dispatch: nil, definition: scope, arguments: []
              else
                new(scope)
              end
            end

            def from_invocation(invocation)
              new(invocation.callable, invocation:)
            end
          end

          def initialize(scope, invocation: nil)
            @scope = scope
            @invocation = invocation
          end

          def calls
            types = scope.any_def_type? ? %i[ send csend super zsuper ] : %i[ send csend ]
            expressions.flat_map do |expression|
              RuboCop::Callbacksystems::Execution::Immediate.new(expression, bindings:, **EXECUTION_OPTIONS)
                .each_with_bindings.filter_map { |node, frame| Call.new(node, frame) if node.type?(*types) }
            end
          end

          def expressions
            if !invocation || invocation.executable?
              RuboCop::Callbacksystems::Execution::Returns.through \
                [ *invocation&.guaranteed_defaults, scope.body ].compact, bindings:
            else
              []
            end
          end

          def bindings
            @bindings ||= invocation&.bindings_over(invocation.argument_bindings)
          end

          def super_body_for(call, definition:)
            node = call.node
            forwarding = RuboCop::Callbacksystems::Execution::SuperArguments.new \
              node, invocation:, bindings: call.bindings
            if forwarding.arguments
              self.class.from_invocation \
                RuboCop::Callbacksystems::Execution::CallableInvocation.new(node, dispatch: forwarding, definition:)
            else
              self.class.new(definition)
            end
          end

          private
            attr_reader :invocation

            class Call
              attr_reader :node, :bindings

              def initialize(node, bindings)
                @node = node
                @bindings = bindings
              end

              def invocation
                @invocation ||= RuboCop::Callbacksystems::Methods::ReflectiveCall.of(node, argument_bindings: bindings)
              end

              def resolved_receiver
                resolver = RuboCop::Callbacksystems::Execution::LocalValue
                resolver.resolve(receiver) || resolver.resolve_stable(receiver, through: node, bindings:)
              end

              private
                delegate :receiver, to: :invocation, private: true
            end
        end

        class HelperWrites
          include RuboCop::Callbacksystems::Helpers

          MESSAGE = "`%<action>s` serves GET requests. `%<helper>s` reaches `%<write>s`. " \
            "Move the write behind a non-GET action."
          CallbackReach = Data.define(:registrations, :action_runs?)

          delegate :action_runs?, to: :callback_reach

          def initialize(action, controller:, records:, controller_hierarchy:, &write)
            @action = action
            @controller = controller
            @records = records
            @controller_hierarchy = controller_hierarchy
            @write = write
          end

          def each
            if action_runs?
              action_calls.each do |call|
                target = write_from(call, trace: action_trace)
                yield finding_for(call, target:) if target
              end
            end

            callback_reach.registrations.each do |registration|
              registration.reachable_callbacks.each do |reference|
                target = callback_write(reference)
                yield finding_for(reference, target:, callback: registration.declaration) if target
              end
            end
          end

          private
            attr_reader :action, :controller, :records, :controller_hierarchy, :write

            def action_calls
              action_trace.body.calls.reject { write.call(it) }
            end

            def action_trace
              @action_trace ||= Trace.new(action.dispatch, CalledBody.at_entry(action.definition), nil)
            end

            def write_from(call, trace:)
              if call.invocation
                invocation = Invocation.new(call, records:, write:)
                if invocation.local?(boundary: trace.body.scope)
                  write_in(controller_methods.dispatches[invocation.operation], trace:) do |definition|
                    invocation.body_of(definition)
                  end
                else
                  invocation.target
                end
              else
                write_in(controller_methods.super_after(trace.dispatch), trace:) do |definition|
                  trace.body.super_body_for(call, definition:)
                end
              end
            end

            def write_in(dispatch, trace:)
              if dispatch
                body = block_given? ? yield(dispatch.definition) : CalledBody.at_entry(dispatch.definition)
                unless trace.visited?(dispatch, execution: body)
                  first_write_in(Trace.new(dispatch, body, trace))
                end
              end
            end

            def first_write_in(trace)
              trace.body.calls.lazy.filter_map { write.call(it) ? it : write_from(it, trace:) }.first
            end

            def controller_methods
              controller_hierarchy.instance_methods_from(controller)
            end

            def finding_for(reference, target:, callback: nil)
              helper, location = origin_of(reference, callback:)
              if callback && !callback.statement.source_range.contains?(location)
                location = callback.invocation.operation_location
              end
              Finding.new(location, message_for(helper:, write: write.call(target)), target.node.source_range)
            end

            def origin_of(reference, callback:)
              if callback && reference.sym_type?
                [ reference.value, reference.source_range ]
              elsif callback
                invocation = callback.invocation
                [ invocation.operation, invocation.operation_location ]
              elsif (invocation = reference.invocation)
                [ invocation.operation, reference.node.loc.selector ]
              else
                [ :super, reference.node.loc.keyword ]
              end
            end

            def message_for(helper:, write:)
              format(MESSAGE, action: action.name, helper:, write:)
            end

            def callback_reach
              @callback_reach ||= begin
                registrations = callback_registrations
                if (halt = registrations.index { halts_action?(it) })
                  reached = registrations.take(halt + 1)
                  reached = reached.reject(&:after?) if reached.last.before?
                  CallbackReach.new(reached, false)
                else
                  CallbackReach.new(registrations, true)
                end
              end
            end

            def callback_registrations
              callbacks = callback_plan.ordered.each_with_object({}) do |site, callbacks|
                callback = ActionCallback.new(site, action_name: action.name)
                site.conditional ? callback.discard_uncertain_from(callbacks) : callback.apply_to(callbacks)
              end
              callback_plan.unplaced.each do |site|
                ActionCallback.new(site, action_name: action.name).discard_uncertain_from(callbacks)
              end
              callbacks.values
            end

            def callback_plan
              @callback_plan ||= controller_hierarchy.callback_plan_from(controller)
            end

            def halts_action?(registration)
              if registration.unconditional? && !registration.after?
                reference = registration.filter.reference
                scope = any_block_type?(reference) ? reference : controller_methods.definitions[reference.value]
                if scope
                  if registration.before?
                    CallbackResponse.new(scope, controller_methods:).performed?
                  else
                    !RuboCop::Callbacksystems::Rails::Callbacks::Continuation.new(scope).accessible?
                  end
                end
              end
            end

            def callback_write(reference)
              if any_block_type?(reference)
                first_write_in(action_trace.with(body: CalledBody.at_entry(reference)))
              else
                write_in(controller_methods.dispatches[reference.value], trace: action_trace)
              end
            end

            class CallbackResponse
              include RuboCop::Callbacksystems::Helpers

              RESPONSE_METHODS = %i[ head redirect_to render ]

              def initialize(scope, controller_methods:)
                @body = CalledBody.at_entry(scope)
                @controller_methods = controller_methods
              end

              def performed?
                statements = body.expressions.flat_map { statements_in(it) }
                response_in(statements) == true
              end

              private
                attr_reader :body, :controller_methods
                delegate :scope, :bindings, to: :body, private: true

                def response_in(statements)
                  if statements.any?
                    if (exit = statements[0...-1].find { exits?(it) })
                      exit.type?(:return, :next) && response_call?(exit)
                    else
                      response_at(statements.last)
                    end
                  end
                end

                def exits?(statement)
                  returns = RuboCop::Callbacksystems::Execution::Returns
                  returns.possible?(statement, bindings:) || (any_block_type?(scope) &&
                    returns.statements_in(statement, include_next: true, bindings:).any?(&:next_type?))
                end

                def response_call?(statement)
                  node = if statement.type?(:return, :next) && statement.children.one?
                    statement.children.first
                  else
                    statement
                  end
                  call = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(node, argument_bindings: bindings)
                  if call&.on_self? && call.method?(*RESPONSE_METHODS)
                    framework_response?(node, name: call.operation) && call.arguments.none? { exits?(it) }
                  end
                end

                def framework_response?(node, name:)
                  !controller_methods.dispatches.key?(name) &&
                    !RuboCop::Callbacksystems::Methods::Refinements.new(node).possibly_active?
                end

                def response_at(statement)
                  if response_call?(statement)
                    true
                  elsif statement.if_type?
                    branch_response(statement)
                  elsif exits?(statement)
                    false
                  end
                end

                def branch_response(statement)
                  branches = RuboCop::Callbacksystems::Execution::ConditionalBranches.of(statement, bindings:)
                  if exits?(branches.condition)
                    false
                  else
                    responses = branches.to_a.map { response_in(statements_in(it)) }
                    if responses.all?(true)
                      true
                    elsif responses.include?(false)
                      false
                    end
                  end
                end
            end

            class Trace < Data.define(:dispatch, :body, :parent)
              def visited?(target, execution:)
                if dispatch == target && same_arguments_as?(execution)
                  true
                else
                  parent&.visited?(target, execution:)
                end
              end

              private
                def same_arguments_as?(execution)
                  existing = body.bindings&.literal_arguments
                  incoming = execution.bindings&.literal_arguments
                  !existing || !incoming || existing == incoming
                end
            end

            class Invocation
              include RuboCop::Callbacksystems::Helpers

              delegate :operation, to: :dispatch

              def initialize(call, records:, write:)
                @call = call
                @dispatch = call.invocation
                @records = records
                @write = write
              end

              def local?(boundary:)
                dispatch.on_self? && self_preserved_between?(call.node, boundary:)
              end

              def target
                if definition
                  body_of(definition).calls.find { write.call(it) }
                end
              end

              def body_of(definition)
                CalledBody.from_invocation \
                  RuboCop::Callbacksystems::Execution::CallableInvocation.new(call.node, dispatch:, definition:)
              end

              private
                attr_reader :call, :records, :write, :dispatch

                def definition
                  @definition ||= records.active_record_class_method_of \
                    dispatch.receiver, name: operation, at: call.node
                end
            end

            class ActionCallback
              include RuboCop::Callbacksystems::Helpers
              include RuboCop::Callbacksystems::Rails::Callbacks

              def initialize(site, action_name:)
                @site = site
                @invocation = site.declaration.invocation
                @action_name = action_name
                @callback = RuboCop::Callbacksystems::Rails::ActionController::Callback.new(site.declaration)
              end

              def apply_to(callbacks)
                if resets_chain?
                  reset(callbacks)
                elsif kind && changes?
                  known_filters.each { apply_filter(it, to: callbacks) }
                end
              end

              def discard_uncertain_from(callbacks)
                if resets_chain?
                  reset(callbacks)
                elsif kind && possibly_changes?
                  discard_named_from(callbacks)
                end
              end

              private
                attr_reader :site, :invocation, :action_name, :callback

                delegate :statement, to: :site, private: true
                delegate :kind, :process_action_registration?, :skipped?, :static_filters?, :known_filters,
                  to: :callback, private: true

                def resets_chain?
                  reset_callback_event_of(invocation, through: statement, on_target: site.declaration.on_target?) ==
                    RuboCop::Callbacksystems::Rails::ActionController::PROCESS_ACTION
                end

                def reset(callbacks)
                  callbacks.delete_if { |_key, registration| site.ancestors.include?(registration.owner) }
                end

                def changes?
                  !skipped? || static_filters?
                end

                def apply_filter(filter, to:)
                  identity = [ kind, filter.identity ]
                  if skipped?
                    apply_skip(identity, to:)
                  else
                    registration = Registration.new \
                      filter, site.owner, site.declaration, registers_for_action?, predicates, kind
                    registration.insert_in(to, identity:, prepend: prepended?)
                  end
                end

                def apply_skip(identity, to:)
                  if (key = to.each_key.find { it.take(2) == identity })
                    if conditional_options.any?
                      registration = to.fetch(key).with_skip(predicates, applies: !skips_action?)
                      owner = site.ancestors.include?(registration.owner) ? site.owner : registration.owner
                      to[key] = registration.with(owner:)
                    elsif skips_action?
                      to.delete(key)
                    end
                  end
                end

                def conditional_options
                  @conditional_options ||= condition_keys.filter_map { active_option_for(it) }
                end

                def condition_keys
                  return CONDITION_OPTIONS if process_action_registration?

                  CONDITION_OPTIONS + RuboCop::Callbacksystems::Rails::ActionController::ACTION_FILTER_OPTIONS
                end

                def active_option_for(key)
                  if (pair = callback_options.option_for(key))
                    option = Option.new(pair, through: statement)
                    option unless option.inactive_action_filter?
                  end
                end

                def callback_options
                  site.declaration.options
                end

                def predicates
                  conditions = RuboCop::Callbacksystems::Rails::Callbacks::Conditions.new \
                    callback_options, through: statement
                  conditions.groups.to_h do |name, predicates|
                    [ name, action_gate_for(name) + predicates ]
                  end
                end

                def action_gate_for(name)
                  filter = RuboCop::Callbacksystems::Rails::ActionController::CONDITION_ACTION_FILTERS[name]
                  option = active_option_for(filter) unless process_action_registration?
                  if option
                    matches = option.allows?(action_name, skipping: false)
                    [ RuboCop::Callbacksystems::Rails::Callbacks::Conditions::Predicate.new(nil, matches) ]
                  else
                    []
                  end
                end

                def skips_action?
                  return true if conditional_options.any? { it.allows?(action_name, skipping: true) }

                  conditional_options.empty? if static_options?
                end

                def static_options?
                  static_filters? && callback_options.effective_elements.all? { it.pair_type? && static_option?(it) }
                end

                def static_option?(pair)
                  option = Option.new(pair, through: statement)
                  option.literal_condition? || action_filter?(option) || known_registration_option?(option)
                end

                def action_filter?(option)
                  !process_action_registration? && option.action_filter?
                end

                def known_registration_option?(option)
                  skipped? ? option.raise_option? : option.prepend_option?
                end

                def registers_for_action?
                  static_options? && conditional_options.all? { it.allows?(action_name, skipping: false) }
                end

                def prepended?
                  invocation.operation.start_with?("prepend_") ||
                    callback_option_value_of(callback_options.option_for(:prepend), through: statement)&.true_type?
                end

                def possibly_changes?
                  !skipped? || skips_action? != false
                end

                def discard_named_from(callbacks)
                  names = known_filters.filter_map(&:symbolic_name)
                  callbacks.delete_if { |(timing, name), _| timing == kind && names.include?(name) }
                end

                class Registration < Data.define(:filter, :owner, :declaration, :applies, :predicates, :timing)
                  def reachable_callbacks
                    RuboCop::Callbacksystems::Rails::Callbacks::Conditions.references_in \
                      predicates, filter: applies ? filter.reference : nil
                  end

                  def insert_in(callbacks, identity:, prepend:)
                    key = filter.symbolic_name ? identity : [ *identity, Object.new ]
                    callbacks.delete(key)
                    if prepend
                      callbacks.replace({ key => self }.merge(callbacks))
                    else
                      callbacks[key] = self
                    end
                  end

                  def with_skip(conditions, applies:)
                    merged = RuboCop::Callbacksystems::Rails::Callbacks::Conditions.merging_skip \
                      predicates, skip: conditions
                    with(applies: self.applies && applies, predicates: merged)
                  end

                  def after?
                    timing == :after
                  end

                  def unconditional?
                    applies && predicates.values.flatten.all? { it.matches == true }
                  end

                  def before?
                    timing == :before
                  end
                end

                class Option
                  include RuboCop::Callbacksystems::Helpers
                  include RuboCop::Callbacksystems::Rails::Callbacks

                  def initialize(pair, through:)
                    @pair = pair
                    @through = through
                  end

                  def literal_condition?
                    CONDITION_OPTIONS.include?(name) && literal_callback_matches(pair, through:).none?(&:nil?)
                  end

                  def action_filter?
                    action_filter_name? && (value.falsey_literal? || values.all? { it.type?(:str, :sym) })
                  end

                  def inactive_action_filter?
                    action_filter_name? && value.falsey_literal?
                  end

                  def raise_option?
                    name == :raise && value.boolean_type?
                  end

                  def prepend_option?
                    name == :prepend && value.boolean_type?
                  end

                  def allows?(action_name, skipping:)
                    matches = matches_for(action_name)
                    skipping ? matches.any? : matches.all?
                  end

                  private
                    attr_reader :pair, :through

                    def name
                      symbol_value_of(pair.key)
                    end

                    def action_filter_name?
                      RuboCop::Callbacksystems::Rails::ActionController::ACTION_FILTER_OPTIONS.include?(name)
                    end

                    def value
                      @value ||= callback_option_value_of(pair, through:)
                    end

                    def values
                      callback_option_members(value, through:)
                    end

                    def matches_for(action_name)
                      if CONDITION_OPTIONS.include?(name)
                        literal_callback_matches(pair, through:)
                      else
                        [ matches_action?(action_name) ]
                      end
                    end

                    def matches_action?(action_name)
                      if action_filter?
                        included = values.any? { it.value.to_s == action_name.to_s }
                        name == :only ? included : !included
                      end
                    end
                end
            end
        end

        class RequestStateReceiver
          include RuboCop::Callbacksystems::Rails::ActionController

          def initialize(receiver, bindings: nil)
            @receiver = receiver
            @bindings = bindings
          end

          def request_state?
            ReceiverPath.new(receiver, bindings:).any? { it.on_self? && it.method?(*REQUEST_STATE_READERS) }
          end

          private
            attr_reader :receiver, :bindings

            class ReceiverPath
              include Enumerable

              def initialize(receiver, bindings: nil)
                @receiver = receiver
                @bindings = bindings
              end

              def each
                if block_given?
                  current = receiver
                  until current.nil?
                    current = if (invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(current))
                      yield invocation
                      invocation.receiver
                    else
                      next_receiver(current)
                    end
                  end
                else
                  to_enum(__method__)
                end
              end

              private
                attr_reader :receiver, :bindings

                def next_receiver(node)
                  if node.begin_type? && node.children.one?
                    node.children.first
                  elsif node.lvar_type?
                    local_receiver(node)
                  end
                end

                def local_receiver(node)
                  value = RuboCop::Callbacksystems::Execution::LocalValue.resolve(node) || bindings&.value_of(node)
                  value unless value.equal?(node)
                end
            end
        end
    end
end

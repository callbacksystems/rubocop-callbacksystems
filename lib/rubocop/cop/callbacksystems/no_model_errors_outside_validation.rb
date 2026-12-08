# Rails rebuilds validation errors when it runs `valid?`. Checks that add errors from a save action or an
# unregistered helper can make the same object look valid to other callers. Forwarding errors from a rejected record
# during a failed save is allowed.
#
# @example
#   # bad
#   class CheckoutForm
#     include ActiveModel::Model
#
#     def save
#       errors.add(:address, :undeliverable) unless deliverable_address?
#       errors.empty? && place_order
#     end
#   end
#
#   # good
#   class CheckoutForm
#     include ActiveModel::Model
#
#     validate :deliverable_address
#
#     def save
#       valid? && place_order
#     end
#
#     private
#       def deliverable_address
#         errors.add(:address, :undeliverable) unless deliverable_address?
#       end
#   end
class RuboCop::Cop::Callbacksystems::NoModelErrorsOutsideValidation < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  MESSAGE = "This changes model errors outside the checks that determine `valid?`. " \
    "Register the check with `validate` and call `valid?` before persisting."
  SAVE_MESSAGE = "This validator also changes model errors on a save path outside `valid?`. " \
    "Remove the direct call from the save path."
  AFTER_VALIDATION_MESSAGE = "This changes model errors after the validation checks return, which can leave the " \
    "errors inconsistent with `valid?`. Keep the change in the validation itself."

  def on_new_investigation
    super
    @models = nil
  end

  def on_class(node)
    report_each Errors.new(node, models:) if node.source.include?("errors")
  end

  alias on_module on_class

  private
    def models
      @models ||= Models.new(declarations)
    end

    class Errors
      def initialize(owner, models:)
        @owner = owner
        @models = models
      end

      def each_offense
        mutations.each do |call|
          if (message = message_for(call)) && !forwarded?(call)
            yield RuboCop::Callbacksystems::Offense.new(call, message)
          end
        end
      end

      private
        attr_reader :owner, :models

        def mutations
          flows.flat_map { it.mutations_in(owner) }.uniq(&:object_id)
        end

        def flows
          @flows ||= models.validations_for(owner)
        end

        def message_for(call)
          if flows.any? { it.saved_outside_validation?(call) }
            SAVE_MESSAGE
          elsif flows.any? { it.changes_errors_after_validation?(call) }
            AFTER_VALIDATION_MESSAGE
          elsif flows.none? { it.covers?(call) }
            MESSAGE
          end
        end

        def forwarded?(call)
          ForwardedErrors.new(call, readers: models.readers_for(owner)).forwarded?
        end
    end

    class ForwardedErrors
      include RuboCop::Callbacksystems::Helpers

      ERROR_READERS = %i[ [] each first full_messages full_messages_for last messages messages_for to_a where ]
      ERROR_ARGUMENT_POSITIONS = { add: 1, import: 0, merge!: 0 }

      def initialize(call, readers:)
        @call = call
        @readers = readers
      end

      def forwarded?
        if branch
          rejected_write? && value_from_record? { rescued_record?(it) }
        else
          ReturnedSave.new(call, readers:).failures.any? do |failure|
            failure.results.any? { ReturnedFalse.new(call, within: it).returned? } &&
              value_from_record? { failure.record?(it) }
          end
        end
      end

      private
        attr_reader :call, :readers

        def branch
          @branch ||= call.each_ancestor(:resbody, :any_def).first.then { it if it&.resbody_type? }
        end

        def rejected_write?
          branch.exceptions.one? && record_invalid? && ReturnedFalse.new(call, within: branch.body).returned?
        end

        def record_invalid?
          unrooted_constant_name_of(branch.exceptions.first) == RuboCop::Callbacksystems::Rails::ClassNames::RECORD_INVALID
        end

        def value_from_record?
          Enumerator.produce(forwarded_value) { source_of(it) }.lazy.take_while(&:itself).any? do |expression|
            accessor = errors_accessor_of(expression)
            accessor && yield(accessor.receiver)
          end
        end

        def forwarded_value
          invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
          position = ERROR_ARGUMENT_POSITIONS[invocation.operation]
          invocation.arguments[position] if position
        end

        def source_of(expression)
          case expression.type
          when :lvar then iteration_source_of(expression)
          when :send, :csend then derived_source_of(expression)
          end
        end

        def iteration_source_of(reference)
          iterator = RuboCop::Callbacksystems::Methods::ReflectiveCall.of \
            RuboCop::Callbacksystems::Execution::LocalValue.new(reference).binding_call
          iterator.receiver if iterator&.method?(:each)
        end

        def derived_source_of(expression)
          invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(expression)
          if invocation.method?(:message) && invocation.receiver&.lvar_type?
            iteration_source_of(invocation.receiver)
          elsif ERROR_READERS.include?(invocation.operation)
            invocation.receiver
          end
        end

        def rescued_record?(receiver)
          record = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(receiver)
          record&.method?(:record) && record.arguments.empty? && rescued_exception?(record.receiver)
        end

        def rescued_exception?(reference)
          reference&.lvar_type? && reference.name == branch.exception_variable&.name &&
            !name_rebound_between?(reference.name, node: reference, boundary: branch) &&
            nodes_in(branch.body, :lvasgn).none? { it.name == reference.name }
        end

        class ReturnedFalse
          include RuboCop::Callbacksystems::Helpers

          def initialize(mutation, within:)
            @mutation = mutation
            @body = within
          end

          def returned?
            if false_result?(tail) && returns_from_method?
              span = mutation.source_range.end_pos...tail.source_range.begin_pos
              !competing_return_in?(body, span:) && !overridden_by_ensure?
            end
          end

          private
            attr_reader :mutation, :body

            def false_result?(expression)
              expression.false_type? ||
                (expression.return_type? && expression.children.one? && returned_expression_of(expression).false_type?)
            end

            def tail
              @tail ||= statements_in(body).last
            end

            def returns_from_method?
              tail.return_type? ? method_exit?(tail) : method_result?(tail)
            end

            def method_exit?(node)
              if node.return_type?
                RuboCop::Callbacksystems::Execution::CallableInvocation.return_scope_of(node).equal?(scope)
              else
                node.equal?(scope)
              end
            end

            def scope
              enclosing_method_of(mutation)
            end

            def method_result?(node)
              parent = node.parent
              result_position?(node) && (method_exit?(parent) || method_result?(parent))
            end

            def result_position?(node)
              parent = node.parent
              case parent.type
              when :def, :defs, :resbody then parent.body.equal?(node)
              when :begin, :kwbegin then !node.right_sibling
              when :if then !parent.condition.equal?(node)
              when :rescue then rescue_result?(node)
              when :return, :ensure then clause_result?(node)
              when :lvasgn, :ivasgn, :cvasgn, :gvasgn, :casgn then parent.children.last.equal?(node)
              else false
              end
            end

            def rescue_result?(node)
              parent = node.parent
              node.resbody_type? || (parent.else_branch || parent.body).equal?(node)
            end

            def clause_result?(node)
              parent = node.parent
              parent.return_type? ? parent.children.one? : parent.children.first.equal?(node)
            end

            def competing_return_in?(expression, span:)
              RuboCop::Callbacksystems::Execution::Returns.statements_in(expression).any? do |exit|
                span.cover?(exit.source_range.begin_pos) && !false_result?(exit)
              end
            end

            def overridden_by_ensure?
              tail.each_ancestor.take_while { !it.equal?(scope) }.any? do |ancestor|
                if ancestor.ensure_type?
                  cleanup = ancestor.children.last
                  if cleanup && !cleanup.source_range.contains?(tail.source_range)
                    span = cleanup.source_range.begin_pos...cleanup.source_range.end_pos
                    competing_return_in?(cleanup, span:)
                  end
                end
              end
            end
        end

        class ReturnedSave
          include RuboCop::Callbacksystems::Helpers

          def initialize(mutation, readers:)
            @mutation = mutation
            @readers = readers
          end

          def failures
            Enumerator.produce(mutation, &:parent).take_while { it && !lexical_definition?(it) }.flat_map do |node|
              [ conditional_failure_of(node), *failures_before(node) ].compact
            end
          end

          private
            attr_reader :mutation, :readers

            def conditional_failure_of(node)
              if node.parent.if_type?
                check = SaveCheck.new(node.parent)
                failure(check, result: node) if check.failure.equal?(node)
              end
            end

            def failure(check, result:)
              record = check.receiver
              Failure.new(record, check: check.save_expression, result:, mutation:, readers:) if record
            end

            def failures_before(node)
              statements_before(node).filter_map do |statement|
                if statement.if_type?
                  check = SaveCheck.new(statement)
                  branch = check.success
                  if branch && RuboCop::Callbacksystems::Execution::Returns.guaranteed?(branch)
                    failure(check, result: node.parent)
                  end
                end
              end
            end

            class SaveCheck
              delegate :condition, to: :branch

              def initialize(branch)
                @branch = branch
              end

              def success
                branch.children[negated? ? 2 : 1]
              end

              def failure
                branch.children[negated? ? 1 : 2]
              end

              def receiver
                save = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(save_expression)
                save.receiver if save&.method?(:save)
              end

              def save_expression
                input = negated? ? condition.receiver : condition
                RuboCop::Callbacksystems::Execution::LocalValue.resolve(input) || input
              end

              private
                attr_reader :branch

                def negated?
                  condition.call_type? && condition.method?(:!) && condition.arguments.empty?
                end
            end

            class Failure
              include RuboCop::Callbacksystems::Helpers

              def initialize(receiver, check:, result:, mutation:, readers:)
                @receiver = receiver
                @check = check
                @result = result
                @mutation = mutation
                @readers = readers
              end

              def record?(reference)
                if reference
                  comparison = References.new(resolved(reference), captured: resolved(receiver))
                  comparison.same_value? || retains?(comparison)
                end
              end

              def results
                Enumerator.produce(mutation, &:parent).slice_after { it.equal?(result) }.first
              end

              private
                attr_reader :receiver, :check, :mutation, :result, :readers

                def resolved(reference)
                  RuboCop::Callbacksystems::Execution::LocalValue.resolve(reference) || reference
                end

                def retains?(comparison)
                  origin = comparison.origin
                  case origin
                  when Symbol then unchanged_storage?(origin, span: comparison.read_span)
                  when RuboCop::AST::Node
                    unchanged_variable?(origin, span: comparison.read_span)
                  end
                end

                def unchanged_storage?(name, span:)
                  if (storage = readers.storage_for(name))
                    !readers.storage_changed?([ name, storage ], scope:, span:)
                  end
                end

                def scope
                  enclosing_method_of(mutation)
                end

                def unchanged_variable?(reference, span:)
                  if reference.ivar_type?
                    !readers.storage_changed?([ reference.name ], scope:, span:)
                  else
                    unchanged_local?(reference)
                  end
                end

                def unchanged_local?(reference)
                  unless name_rebound_between?(reference.name, node: reference, boundary: scope)
                    nodes_in(scope.body, :lvasgn).none? do |assignment|
                      assignment.name == reference.name && write_span.cover?(assignment.source_range.begin_pos)
                    end
                  end
                end

                def write_span
                  check.source_range.end_pos...mutation.source_range.begin_pos
                end

                class References
                  include RuboCop::Callbacksystems::Helpers

                  def initialize(observed, captured:)
                    @observed = observed
                    @captured = captured
                  end

                  def same_value?
                    observed.equal?(captured)
                  end

                  def origin
                    if observed == captured && captured.type?(:lvar, :ivar)
                      observed
                    elsif (name = reader_of(captured))
                      name if reader_of(observed) == name
                    end
                  end

                  def read_span
                    first, last = [ observed, captured ].map(&:source_range).sort_by(&:begin_pos)
                    first.end_pos...last.begin_pos
                  end

                  private
                    attr_reader :observed, :captured

                    def reader_of(node)
                      if call_on_self?(node)
                        call = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
                        call.operation if call.arguments.empty?
                      end
                    end
                end
            end
        end
    end

    class Models
      def initialize(declarations)
        @declarations = declarations
        @validations = {}.compare_by_identity
        @readers = {}.compare_by_identity
      end

      def validations_for(owner)
        consumers_of(owner).filter_map do |candidate|
          validation = validation_for(candidate)
          validation if validation&.includes?(owner)
        end
      end

      def readers_for(owner)
        readers[owner] ||= Readers.new(owner, declarations:)
      end

      private
        attr_reader :declarations, :validations, :readers

        def consumers_of(owner)
          definitions = declarations.local_definitions + declarations.indexed_class_consumers_of(owner)
          ([ owner ] + definitions).uniq(&:object_id).select(&:class_type?)
        end

        def validation_for(owner)
          validations.fetch(owner) do
            validations[owner] = RuboCop::Callbacksystems::Rails::Validation::Model.new(owner, declarations:).validation
          end
        end
    end

    class Readers
      include RuboCop::Callbacksystems::Helpers
      include RuboCop::Callbacksystems::Rails::ClassNames
      include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

      def initialize(owner, declarations:)
        @owner = owner
        @declarations = declarations
        @storage = {}
      end

      def storage_changed?(names, scope:, span:)
        StorageChanges.new(names, instance_methods:) { storage_for(it) }.within?(scope, span:)
      end

      def storage_for(name)
        storage.fetch(name) { storage[name] = find_storage(name) }
      end

      private
        attr_reader :owner, :declarations, :storage

        def instance_methods
          @instance_methods ||= RuboCop::Callbacksystems::ClassStructure::InstanceMethods.new(lookup)
        end

        def lookup
          @lookup ||= RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new \
            declarations.hierarchy_of(owner), declarations:
        end

        def find_storage(name)
          unless guarded_definitions.any? { it.method?(name) }
            if (definition = instance_methods.definitions[name])
              instance_variable_of(definition.body) if definition.arguments.children.empty?
            elsif generated_reader?(name)
              name
            end
          end
        end

        def guarded_definitions
          @guarded_definitions ||= fragments.flat_map do |fragment|
            direct = statements_in(fragment.body).flat_map { instance_method_definitions_in(it) }
            execution = RuboCop::Callbacksystems::Execution::Immediate.new(fragment.body, follow_conditions: true)
            execution.definitions.select { it.def_type? && self_preserved_between?(it, boundary: fragment) } - direct
          end
        end

        def fragments
          @fragments ||= lookup.owners.flat_map { lookup.fragments_of(it) }
        end

        def instance_variable_of(body)
          value = returned_expression_of(body) if body
          if value&.ivar_type?
            value.name
          elsif value&.or_asgn_type? && value.children.first.ivasgn_type?
            value.children.first.name
          end
        end

        def generated_reader?(name)
          sites = reader_sites.select { reader_name?(it, name:) }
          sites.any? && !instance_methods.possibly_defined?(name) { sites.exclude?(it) }
        end

        def reader_sites
          @reader_sites ||= fragments.flat_map { statements_in(it.body) }
        end

        def reader_name?(statement, name:)
          call = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(statement)
          if call&.on_self? && generated_name?(call, name:)
            root = enclosing_class_or_module_of(statement)
            declarations.hierarchy_of(root).none? { declarations.singleton_method_named?(it, [ call.operation ]) }
          end
        end

        def generated_name?(call, name:)
          if call.method?(*RuboCop::Callbacksystems::Methods::Macros::ACCESSORS)
            RuboCop::Callbacksystems::Methods::StatementDefinitions.accessor_names_of(call)&.include?(name)
          elsif ASSOCIATION_KINDS[call.operation] == :record && active_record?
            literal_method_name_of(call.first_argument) == name
          end
        end

        def active_record?
          declarations.inherits_from?(owner, framework: [ ACTIVE_RECORD_BASE ], convention: APPLICATION_RECORD)
        end

        class StorageChanges
          include RuboCop::Callbacksystems::Helpers

          REFLECTIVE_WRITES = %i[ instance_variable_set remove_instance_variable ]
          BlockExecution = Data.define(:invocation, :frame)

          def initialize(names, instance_methods:, &reader_storage)
            @names = names.to_set { normalized(it) }
            @instance_methods = instance_methods
            @reader_storage = reader_storage
            @active = {}.compare_by_identity
          end

          def within?(scope, span:)
            frame = Frame.without_invocation(instance_methods.dispatch_of(scope), method_table: instance_methods)
            events_in(scope.body, frame:).any? do |event|
              span.cover?(event.node.source_range.begin_pos) && changes_at?(event)
            end
          end

          private
            attr_reader :names, :instance_methods, :reader_storage, :active

            def normalized(name)
              name.to_s.delete_prefix("@")
            end

            def events_in(expression, frame:)
              execution = RuboCop::Callbacksystems::Execution::Immediate.new \
                expression, follow_conditions: true, bindings: frame
              execution.nodes_of_type(:ivasgn, :send, :csend, :super, :zsuper, :yield).filter_map do |node|
                event = Event.new(node, frame)
                event unless event.in_deferred_block? { known_block_invocation?(it) }
              end
            end

            def known_block_invocation?(call)
              call.on_self? && instance_methods.dispatches[call.operation]
            end

            def changes_at?(event)
              node = event.node
              if self_preserved_between?(node, boundary: event.frame.scope)
                case node.type
                when :ivasgn then names.include?(normalized(node.name))
                when :super, :zsuper then changes_through_super?(event)
                when :yield then changes_in_passed_block?(event.block_execution)
                else changes_through_call?(event)
                end
              end
            end

            def changes_through_super?(event)
              frame = event.frame
              if (dispatch = instance_methods.super_after(frame.dispatch))
                changes_in_super?(event.inheriting(dispatch))
              else
                instance_methods.possibly_defined? \
                  frame.dispatch.definition.method_name, after: frame.dispatch.position || -1
              end
            end

            def changes_in_super?(frame)
              if (invocation = frame.method_invocation)
                changes_in_invocation?(invocation, frame:)
              else
                changes_in?(frame)
              end
            end

            def changes_in_invocation?(invocation, frame:)
              if (expressions = invocation.expressions)
                evaluated = frame.with(scope: invocation.callable, bindings: invocation.bindings_over(frame.bindings))
                changes_in?(evaluated, expressions:)
              end
            end

            def changes_in?(frame, expressions: [ frame.scope.arguments, frame.scope.body ])
              calls = active[frame.scope] ||= []
              arguments = frame.recursion_arguments
              if calls.any? { it && arguments ? it == arguments : true }
                true
              else
                calls << arguments
                begin
                  expressions.any? do |expression|
                    events_in(expression, frame:).any? { changes_at?(it) }
                  end
                ensure
                  calls.pop
                end
              end
            end

            def changes_in_passed_block?(execution)
              if execution
                changes_in_invocation?(execution.invocation, frame: execution.frame)
              end
            end

            def changes_through_call?(event)
              invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.of(event.node, bindings: event.frame)
              if invocation&.visible?
                changes_in_invocation?(invocation, frame: event.frame)
              else
                call = event.invocation
                if event.frame.invokes_block_parameter?(call)
                  changes_in_passed_block?(event.block_execution)
                elsif call.on_self?
                  changes_on_self?(Call.new(event, call))
                end
              end
            end

            def changes_on_self?(call)
              invocation = call.invocation
              if invocation.method?(*REFLECTIVE_WRITES)
                reflective_write?(invocation)
              elsif invocation.method?(*RuboCop::Callbacksystems::Methods::Macros::EVALUATORS)
                invocation.method?(:eval) || !call.node.block_literal?
              elsif invocation.operation
                changes_in_method?(call)
              else
                true
              end
            end

            def reflective_write?(call)
              binding = literal_method_name_of(call.first_argument)
              binding.nil? || names.include?(normalized(binding))
            end

            def changes_in_method?(call)
              name = call.invocation.operation
              if name.to_s.end_with?("=") && names.include?(name.to_s.delete_suffix("="))
                true
              elsif reader_storage.call(name)
                false
              elsif (dispatch = instance_methods.dispatches[name])
                frame = call.entering(dispatch)
                changes_in_invocation?(frame.method_invocation, frame:)
              else
                instance_methods.possibly_defined?(name)
              end
            end

            class Event < Data.define(:node, :frame)
              include RuboCop::Callbacksystems::Helpers

              def in_deferred_block?
                node.each_ancestor.take_while { !it.equal?(frame.scope) }.any? do |ancestor|
                  if any_block_type?(ancestor) && inside_body_of?(ancestor)
                    site = self.class.new(ancestor.send_node, frame)
                    site.defers_attachment? || yield(site.invocation)
                  end
                end
              end

              def defers_attachment?
                node.type?(:super, :zsuper) || invokes_converted_method?
              end

              def invocation
                RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node, argument_bindings: frame)
              end

              def block_execution
                frame.passed_block.invoking(block_call)
              end

              def inheriting(dispatch)
                forwarding = RuboCop::Callbacksystems::Execution::SuperArguments.new \
                  node, invocation: frame.method_invocation, bindings: frame
                if forwarding.arguments
                  invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.new \
                    node, dispatch: forwarding, definition: dispatch.definition
                  frame.with(dispatch:, method_invocation: invocation, passed_block: supplied_block)
                else
                  Frame.without_invocation(dispatch, method_table: frame.method_table)
                    .with(passed_block: supplied_block)
                end
              end

              def supplied_block
                PassedBlock.at(self)
              end

              private
                def inside_body_of?(block)
                  !block.send_node.equal?(node) && block_body_contains?(block, node)
                end

                def invokes_converted_method?
                  method = frame.passed_block
                  method.is_a?(MethodBlock) && method.target_known_at?(block_call)
                end

                def block_call
                  BlockCall.new(self)
                end
            end

            class Frame < Data.define(:scope, :dispatch, :bindings, :method_invocation, :passed_block, :method_table)
              include RuboCop::Callbacksystems::Helpers

              class << self
                def without_invocation(dispatch, method_table:)
                  new(scope: dispatch.definition, dispatch:, bindings: nil, method_invocation: nil,
                    passed_block: PassedBlock::UNKNOWN, method_table:)
                end
              end

              def value_of(node, through: nil)
                if block_test?(node) && !passed_block.presence.nil?
                  RuboCop::AST::Node.new(passed_block.presence.to_s.to_sym)
                else
                  bindings&.value_of(node, through:) ||
                    RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(node, through:)
                end
              end

              def recursion_arguments
                bindings&.literal_arguments if scope.any_def_type? && passed_block.presence == false
              end

              def invokes_block_parameter?(call)
                call.method?(*RuboCop::Callbacksystems::Methods::ReflectiveCall::METHOD_INVOCATIONS) &&
                  reads_block_parameter?(call.receiver)
              end

              def forwarded_block_for(argument)
                reference = argument.children.first
                passed_block if reference.nil? || reads_block_parameter?(reference)
              end

              private
                def block_test?(node)
                  bare_send?(node) && node.method?(:block_given?) && node.arguments.empty? &&
                    enclosing_method_of(node).equal?(dispatch.definition)
                end

                def reads_block_parameter?(reference)
                  if reference&.lvar_type?
                    parameter = dispatch.definition.arguments.children.find(&:blockarg_type?)
                    RuboCop::Callbacksystems::Execution::LocalValue.new(reference).reads_parameter?(parameter)
                  end
                end
            end

            class Call < Data.define(:event, :invocation)
              delegate :node, :frame, to: :event

              def entering(dispatch)
                method_invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.new \
                  node, dispatch: invocation, definition: dispatch.definition
                frame.with(dispatch:, method_invocation:, passed_block: event.supplied_block)
              end
            end

            class PassedBlock < Data.define(:definition, :frame, :presence)
              ABSENT = new(nil, nil, false)
              UNKNOWN = new(nil, nil, nil)

              class << self
                def at(event)
                  Site.new(event).block
                end
              end

              def invoking(call)
                if definition
                  BlockExecution.new(call.invocation_of(definition), frame)
                end
              end

              private
                class Site
                  include RuboCop::Callbacksystems::Helpers

                  def initialize(event)
                    @event = event
                  end

                  def block
                    if (definition = attached)
                      PassedBlock.new(definition, frame, true)
                    elsif (argument = block_pass)
                      block_from(argument)
                    elsif super_call?
                      frame.passed_block
                    else
                      ABSENT
                    end
                  end

                  private
                    attr_reader :event
                    delegate :node, :frame, to: :event, private: true
                    delegate :parent, to: :node, private: true

                    def attached
                      parent if any_block_type?(parent) && parent.send_node.equal?(node)
                    end

                    def block_pass
                      argument = node.child_nodes.last
                      argument if argument&.type?(:block_pass, :forwarded_args)
                    end

                    def block_from(argument)
                      if (forwarded = frame.forwarded_block_for(argument))
                        forwarded
                      elsif (definition = literal_callable_of(argument))
                        PassedBlock.new(definition, frame, true)
                      elsif (method = MethodBlock.of(argument.children.first, frame:))
                        method
                      else
                        empty_block_pass?(argument) ? ABSENT : UNKNOWN
                      end
                    end

                    def super_call?
                      node.type?(:super, :zsuper)
                    end
                end
            end

            class BlockCall < Data.define(:event)
              delegate :node, :frame, :supplied_block, to: :event
              delegate :method_table, to: :frame

              def invocation_of(definition, arguments: nil)
                RuboCop::Callbacksystems::Execution::BlockInvocation.new(node, definition:, bindings: frame, arguments:)
              end

              def block_parameter?
                frame.invokes_block_parameter?(event.invocation)
              end

              def first_argument
                arguments.first
              end

              def arguments
                RuboCop::Callbacksystems::Execution::BlockInvocation.arguments_at(node, bindings: frame)
              end
            end

            class MethodBlock < Data.define(:selector, :frame, :lookup)
              include RuboCop::Callbacksystems::Helpers

              class << self
                def of(reference, frame:)
                  reference = frame.value_of(reference)
                  if reference.sym_type?
                    new(reference.value, frame, nil)
                  elsif (lookup = lookup_of(reference, methods: frame.method_table))
                    selector = RuboCop::Callbacksystems::Methods::ReflectiveCall.selector_of(lookup.first_argument)
                    new(selector, frame, lookup)
                  end
                end

                private
                  def lookup_of(reference, methods:)
                    lookup = RuboCop::Callbacksystems::Methods::ReflectiveCall.bound_method_lookup_of(reference)
                    lookup if model_lookup?(lookup) && !methods.possibly_defined?(lookup.operation)
                  end

                  def model_lookup?(lookup)
                    lookup&.on_self? && lookup.method?(:method, :public_method)
                  end
              end

              def target_known_at?(call)
                call.block_parameter? && dispatch_for(call)
              end

              def invoking(call)
                if (dispatch = dispatch_for(call))
                  invocation = call.invocation_of(dispatch.definition, arguments: arguments_from(call))
                  BlockExecution.new(invocation, frame.with(dispatch:, method_invocation: invocation,
                    passed_block: call.supplied_block))
                end
              end

              def presence
                true
              end

              private
                def dispatch_for(call)
                  if lookup
                    dispatch_from_lookup(call.method_table)
                  elsif yielded_self?(call)
                    public_dispatch_from(call.method_table)
                  end
                end

                def dispatch_from_lookup(methods)
                  lookup.method?(:method) ? methods.dispatches[selector] : public_dispatch_from(methods)
                end

                def public_dispatch_from(methods)
                  methods.public_methods_named([ selector ]).first&.dispatch
                end

                def yielded_self?(call)
                  receiver = call.frame.value_of(call.first_argument, through: call.node)
                  receiver&.self_type? && self_preserved_between?(receiver, boundary: enclosing_method_of(receiver))
                end

                def arguments_from(call)
                  lookup ? call.arguments : call.arguments.drop(1)
                end
            end
        end
    end
end

# Use the Rails schema DSL for changes that belong in the schema dump.
# Data backfills have their own deployment and retry lifecycle. Generate a script with `bin/rails generate script NAME`.
#
# @example
#   # bad
#   Order.find_each { |order| order.update!(status: "open") }
#   execute "ALTER TABLE orders ADD COLUMN status varchar"
#
#   # good (schema migration)
#   add_column :orders, :status, :string
#
#   # good (script/backfill_order_status.rb)
#   Order.where(status: nil).find_each { |order| order.update!(status: "open") }
class RuboCop::Cop::Callbacksystems::NoDataChangesInSchemaMigrations < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  def on_new_investigation
    super
    @migrations = {}.compare_by_identity
  end

  def on_send(node)
    if Operation::CANDIDATE_METHODS.include?(node.method_name) || node.assignment?
      migration = migration_of(node)
      report Operation.new(node, records:, migration:) if migration
    end
  end

  alias on_csend on_send

  def on_super(node)
    if (migration = migration_of(node))
      report Operation.new(node, records:, migration:)
    end
  end

  alias on_zsuper on_super

  private
    attr_reader :migrations

    def migration_of(node)
      owner = enclosing_class_or_module_of(node)
      if owner&.class_type?
        migrations.fetch(owner) do
          migration = Migration.new(owner, declarations:)
          migrations[owner] = migration.schema_migration? ? migration : nil
        end
      end
    end

    class Migration
      include RuboCop::Callbacksystems::Helpers
      include RuboCop::Callbacksystems::Rails::ClassNames

      def initialize(owner, declarations:)
        @owner = owner
        @declarations = declarations
      end

      def schema_migration?
        hierarchy.any? { migration_parent?(declarations.superclass_reference_of(it)) }
      end

      def framework_connection_at?(call)
        dispatch_at(call)&.framework_connection?
      end

      def delegates_to_connection?(call, invocation:)
        dispatch_at(call)&.reaches_adapter?(AdapterCall.new(call, invocation))
      end

      def forwards_to_connection?(method, at:)
        dispatch_at(at)&.super_reaches_adapter?(method) if direct_instance_method?(method)
      end

      def instance_method_at(call, name)
        site = CallSite.new(call, owner:)
        instance_methods.definitions[name] if site.receiver_preserved? && !site.singleton?
      end

      private
        attr_reader :owner, :declarations

        def hierarchy
          @hierarchy ||= declarations.hierarchy_of(owner)
        end

        def migration_parent?(reference)
          if versioned_rails_class_name_of(reference) == ACTIVE_RECORD_MIGRATION
            constant = reference.const_type? ? reference : reference.receiver
            framework_constant?(constant, named: ACTIVE_RECORD_MIGRATION, declarations:)
          end
        end

        def dispatch_at(call)
          site = CallSite.new(call, owner:)
          if site.receiver_preserved?
            site.singleton? ? singleton_dispatch : instance_dispatch
          end
        end

        def singleton_dispatch
          @singleton_dispatch ||= Dispatch.new(instance_methods) { singleton_method_named?(it) }
        end

        def instance_methods
          @instance_methods ||= RuboCop::Callbacksystems::ClassStructure::InstanceMethods.new(instance_lookup)
        end

        def instance_lookup
          RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new(hierarchy, declarations:)
        end

        def singleton_method_named?(name)
          hierarchy.any? { declarations.singleton_method_named?(it, [ name ]) }
        end

        def instance_dispatch
          @instance_dispatch ||= Dispatch.new(instance_methods)
        end

        class CallSite
          include RuboCop::Callbacksystems::Helpers

          def initialize(call, owner:)
            @call = call
            @owner = owner
          end

          def receiver_preserved?
            method = enclosing_method_of(call)
            self_preserved_between?(call, boundary: method || owner) &&
              (!method || self_preserved_between?(method, boundary: owner))
          end

          def singleton?
            RuboCop::Callbacksystems::Methods::Domain.new(call).singleton?
          end

          private
            attr_reader :call, :owner
        end

        class Dispatch
          CONNECTION = :connection

          def initialize(instance_methods, &singleton_definition)
            @instance_methods = instance_methods
            @singleton_definition = singleton_definition
          end

          def framework_connection?
            unless singleton_definition&.call(CONNECTION)
              !instance_methods.possibly_defined?(CONNECTION) || wraps_framework_connection?
            end
          end

          def reaches_adapter?(incoming)
            name = incoming.dispatch.operation
            if default_adapter_for?(name)
              !defines?(name) || mixin_reaches_adapter?(incoming)
            end
          end

          def super_reaches_adapter?(method)
            name = method.method_name
            if default_adapter_for?(name)
              dispatch = instance_methods.dispatch_of(method)
              !instance_methods.possibly_defined?(name, after: dispatch.position)
            end
          end

          private
            attr_reader :instance_methods, :singleton_definition

            def wraps_framework_connection?
              chain = SuperChain.new(CONNECTION, instance_methods:)
              chain.framework_entry { ConnectionReturn.new(it).forwards? }.present?
            end

            def default_adapter_for?(name)
              if name != :select && framework_connection?
                %i[ execution_strategy method_missing ].none? { defines?(it) }
              end
            end

            def defines?(name)
              instance_methods.possibly_defined?(name) || singleton_definition&.call(name)
            end

            def mixin_reaches_adapter?(incoming)
              unless singleton_definition
                MixinForwarding.new(incoming, instance_methods:).reaches_adapter?
              end
            end
        end

        class AdapterCall < Data.define(:site, :dispatch)
          def supplied?
            dispatch.arguments.any? { !it.block_pass_type? }
          end

          def invoking(definition)
            RuboCop::Callbacksystems::Execution::CallableInvocation.new(site, dispatch:, definition:)
          end
        end

        class MixinForwarding
          include RuboCop::Callbacksystems::Helpers

          def initialize(incoming, instance_methods:)
            @incoming = incoming
            @instance_methods = instance_methods
          end

          def reaches_adapter?
            calls = [ incoming ]
            chain = SuperChain.new(incoming.dispatch.operation, instance_methods:)
            definition = chain.framework_entry do |candidate|
              calls.replace(forwarded_calls(calls, definition: candidate))
              calls.any?
            end
            if definition
              enclosing_class_or_module_of(definition).module_type? && calls.any?(&:supplied?)
            end
          end

          private
            attr_reader :incoming, :instance_methods

            def forwarded_calls(calls, definition:)
              calls.flat_map { ForwardingCall.new(it, definition:).super_calls }
            end

            class ForwardingCall
              include RuboCop::Callbacksystems::Helpers

              def initialize(incoming, definition:)
                @definition = definition
                @invocation = incoming.invoking(definition)
                @bindings = invocation.bindings_over(incoming.dispatch.argument_bindings)
              end

              def super_calls
                expressions.flat_map do |expression|
                  execution = RuboCop::Callbacksystems::Execution::Immediate.new \
                    expression, bindings:, follow_conditions: true
                  execution.nodes_of_type(:super, :zsuper).filter_map { forwarded_call(it) }
                end
              end

              private
                attr_reader :definition, :invocation, :bindings

                def expressions
                  (invocation.expressions || []).slice_after do |expression|
                    invocation.guaranteed_defaults.include?(expression) &&
                      RuboCop::Callbacksystems::Execution::Returns.guaranteed?(expression, bindings:)
                  end.first || []
                end

                def forwarded_call(node)
                  if self_preserved_between?(node, boundary: definition)
                    forwarding = RuboCop::Callbacksystems::Execution::SuperArguments.new(node, invocation:, bindings:)
                    AdapterCall.new(node, forwarding) if forwarding.arguments
                  end
                end
            end
        end

        class SuperChain
          def initialize(name, instance_methods:)
            @name = name
            @instance_methods = instance_methods
          end

          def framework_entry(&forwarding)
            dispatch = forwarding_chain(&forwarding).last
            if dispatch && !instance_methods.possibly_defined?(name, after: dispatch.position)
              dispatch.definition
            end
          end

          private
            attr_reader :name, :instance_methods

            def forwarding_chain
              visited = Set.new
              dispatches.take_while do |dispatch|
                available?(dispatch, visited:) && yield(dispatch.definition)
              end
            end

            def dispatches
              Enumerator.produce(instance_methods.dispatches[name]) { instance_methods.super_after(it) }
            end

            def available?(dispatch, visited:)
              dispatch&.position && visited.add?(dispatch) && dispatch.definition.method?(name)
            end
        end

        class ConnectionReturn
          include RuboCop::Callbacksystems::Helpers

          def initialize(definition)
            @definition = definition
          end

          def forwards?
            if definition.arguments.children.none? { it.type?(:arg, :kwarg, :mlhs) }
              forwards_result_in?(definition.body)
            end
          end

          private
            attr_reader :definition

            def forwards_result_in?(body)
              statements = returns.through(statements_in(body))
              if (tail = statements.last) && statements[0...-1].all? { exits_forward?(it) }
                if tail.ensure_type?
                  forwards_ensured_result?(tail.children.first, cleanup: tail.children.last)
                else
                  forwards_value?(tail) && exits_forward?(tail)
                end
              end
            end

            def returns
              RuboCop::Callbacksystems::Execution::Returns
            end

            def exits_forward?(body)
              returns.statements_in(body).all? { forwards_value?(it) }
            end

            def forwards_value?(statement)
              value = returned_expression_of(statement)
              case value&.type
              when :zsuper then definition.arguments.children.none? { it.type?(:optarg, :kwoptarg) }
              when :super then value.child_nodes.all?(&:block_pass_type?)
              else false
              end
            end

            def forwards_ensured_result?(protected_body, cleanup:)
              if exits_forward?(cleanup)
                (cleanup && returns.guaranteed?(cleanup)) || forwards_result_in?(protected_body)
              end
            end
        end
    end

    class Operation
      include RuboCop::Callbacksystems::Helpers
      include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

      DATA_MESSAGE = "This schema migration changes stored data. Move the change to a script generated with " \
        "`bin/rails generate script NAME`."
      SQL_MESSAGE = "This schema migration executes raw SQL. Use the Rails schema DSL for schema changes or move " \
        "data work to a script generated with `bin/rails generate script NAME`."
      METHODS = WRITES | ASSOCIATION_WRITES | CONNECTION_TABLE_WRITES | CONNECTION_SQL_EXECUTION |
        NATIVE_SQL_EXECUTION | SQL_FINDERS
      CANDIDATE_METHODS = METHODS | BATCH_ITERATORS | RuboCop::Callbacksystems::Methods::ReflectiveCall::REFLECTIVE_INVOCATIONS

      def initialize(node, records:, migration:)
        @node = node
        @records = records
        @migration = migration
      end

      def offense
        if (message = operation_message)
          RuboCop::Callbacksystems::Offense.new(node.call_type? ? node.loc.selector : node.loc.keyword, message)
        end
      end

      private
        attr_reader :node, :records, :migration

        def operation_message
          if node.type?(:super, :zsuper)
            super_message
          elsif raw_sql?
            SQL_MESSAGE
          elsif connection_table_write? || writes_records?
            DATA_MESSAGE
          end
        end

        def super_message
          method = enclosing_method_of(node)
          name = method&.method_name
          if adapter_super?(method, name:) && migration.forwards_to_connection?(method, at: node)
            CONNECTION_SQL_EXECUTION.include?(name) ? SQL_MESSAGE : DATA_MESSAGE
          end
        end

        def adapter_super?(method, name:)
          schema_operation = CONNECTION_SQL_EXECUTION.include?(name) || CONNECTION_TABLE_WRITES.include?(name)
          schema_operation && RuboCop::Callbacksystems::Execution::SuperArguments
            .possibly_supplied_by?(node, definition: method)
        end

        def raw_sql?
          if SQL_FINDERS.include?(invocation.operation)
            record_receiver?
          elsif CONNECTION_SQL_EXECUTION.include?(invocation.operation)
            invocation.arguments.any? && connection_call?
          elsif NATIVE_SQL_EXECUTION.include?(invocation.operation)
            invocation.arguments.any? && native_connection_call?
          end
        end

        def invocation
          @invocation ||= RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
        end

        def record_receiver?
          records.active_record_receiver?(invocation.receiver) do |call, name|
            migration.instance_method_at(call, name)
          end
        end

        def connection_call?
          records.connection_receiver?(invocation.receiver) { migration.framework_connection_at?(it) } ||
            (invocation.on_self? && migration.delegates_to_connection?(node, invocation:))
        end

        def native_connection_call?
          records.native_connection_receiver?(invocation.receiver) { migration.framework_connection_at?(it) }
        end

        def connection_table_write?
          CONNECTION_TABLE_WRITES.include?(invocation.operation) && connection_call?
        end

        def writes_records?
          if WRITES.include?(invocation.operation)
            record_receiver?
          else
            records.association_write?(node, invocation:) || records.batch_write_of(invocation)
          end
        end
    end
end

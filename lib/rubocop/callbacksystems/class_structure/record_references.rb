# Evidence that a receiver comes from an Active Record model declaration or from one of its query methods.
class RuboCop::Callbacksystems::ClassStructure::RecordReferences
  include RuboCop::Callbacksystems::Helpers
  include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

  RELATION_RECEIVERS = %i[ class relation loaded_relation collection ]
  ACTIVE_RECORD_RECEIVERS = RELATION_RECEIVERS + %i[ record batch_enumerator ]

  Origin = Data.define(:model, :kind)

  delegate :active_record_class_of, to: :declarations

  def initialize(declarations)
    @declarations = declarations
    @models = {}.compare_by_identity
  end

  def active_record_class_method_of(constant, name:, at:)
    declarations.singleton_method_definition_of(active_record_class_of(constant), name:, at:)
  end

  def model_for(reference)
    models[reference] ||= RuboCop::Callbacksystems::Rails::RecordModel.new(reference, declarations:)
  end

  def calls_in(body, methods:)
    execution = RuboCop::Callbacksystems::Execution::Immediate.new \
      body, follow_conditions: true, follow_callables: true
    execution.sends.select do |call|
      invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
      if methods.include?(invocation.operation)
        record_operation?(call, invocation:)
      else
        batch_write_of(invocation, methods:)
      end
    end
  end

  def batch_write_of(invocation, methods: WRITES)
    if BATCH_ITERATORS.include?(invocation.operation)
      block = invocation.last_argument
      batch_block_write_of(invocation, block:, methods:) if block&.block_pass_type?
    end
  end

  def batch_yield_kind_of(method_name, receiver_kind:)
    case receiver_kind
    when :batch_enumerator then BATCH_ENUMERATOR_YIELD_KINDS[method_name]
    when *RELATION_RECEIVERS then BATCH_YIELD_KINDS[method_name]
    end
  end

  def array_receiver?(node)
    reference_to(node).origin&.kind == :array
  end

  def active_record_connection_source?(node)
    framework_constant?(node, named: RuboCop::Callbacksystems::Rails::ClassNames::ACTIVE_RECORD_BASE, declarations:) ||
      RELATION_RECEIVERS.include?(reference_to(node).origin&.kind)
  end

  def active_record_receiver?(node)
    ACTIVE_RECORD_RECEIVERS.include?(reference_to(node).origin&.kind)
  end

  def connection_receiver?(node, &implicit_source)
    Connection.new(node, records: self, implicit_source:).kind.present?
  end

  def native_connection_receiver?(node, &implicit_source)
    Connection.new(node, records: self, implicit_source:).kind == :native
  end

  def queries_in(body, discarded_result: false, follow_next: false)
    deferred_blocks = if discarded_result
      RuboCop::Callbacksystems::Execution::LazyEnumerators.new(body).unconsumed_blocks
    else
      []
    end
    execution = RuboCop::Callbacksystems::Execution::Immediate.new \
      body, deferred_blocks:, follow_next:, follow_conditions: true, follow_callables: true
    execution.sends.select { query?(it) }
  end

  def association_write?(call, invocation: RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call))
    case invocation.operation
    when *COLLECTION_WRITES then reference_to(invocation.receiver).origin&.kind == :collection
    when *ATTACHMENT_WRITES then reference_to(invocation.receiver).origin&.kind == :attachment
    else collection_assignment?(invocation)
    end
  end

  private
    attr_reader :declarations, :models

    def record_operation?(call, invocation:)
      if ASSOCIATION_WRITES.include?(invocation.operation) || call.assignment?
        association_write?(call, invocation:)
      else
        active_record_receiver?(invocation.receiver)
      end
    end

    def batch_block_write_of(invocation, block:, methods:)
      if (writes = BATCH_BLOCK_WRITES[batch_yield_from(invocation)])
        name = symbol_value_of(block.children.first)
        name if writes.include?(name) && methods.include?(name)
      end
    end

    def batch_yield_from(invocation)
      batch_yield_kind_of(invocation.operation, receiver_kind: reference_to(invocation.receiver).origin&.kind)
    end

    def reference_to(node)
      Reference.new(node, records: self)
    end

    def query?(call)
      invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
      if Query::METHODS.include?(invocation.operation)
        Query.new(invocation, reference_to(invocation.receiver).origin).runs?
      end
    end

    def collection_assignment?(invocation)
      invocation.operation&.end_with?("=") && invocation.arguments.one? &&
        reference_to(invocation.receiver).assigns_collection?(invocation.operation)
    end

    class Connection
      include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

      def initialize(node, records:, implicit_source:)
        @node = node
        @records = records
        @implicit_source = implicit_source
      end

      def kind
        case node&.type
        when :send, :csend then call_kind
        when :lvar then local_kind
        end
      end

      private
        attr_reader :node, :records, :implicit_source

        def call_kind
          if adapter_call?
            :adapter
          elsif invocation.method?(NATIVE_CONNECTION_ACCESSOR) && invocation.arguments.empty?
            :native if kind_of(invocation.receiver) == :adapter
          end
        end

        def adapter_call?
          if invocation.method?(CONNECTION_POOL_CHECKOUT)
            invocation.arguments.size <= 1 && source_of(invocation.receiver).pool?
          else
            connection_accessor?
          end
        end

        def invocation
          @invocation ||= RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
        end

        def source_of(receiver)
          Source.new(receiver, records:, implicit_source:)
        end

        def connection_accessor?
          CONNECTION_ACCESSORS.include?(invocation.operation) && invocation.arguments.empty? &&
            (implicit_connection? || source_of(invocation.receiver).known?)
        end

        def implicit_connection?
          invocation.on_self? && invocation.method?(:connection) && implicit_source&.call(node)
        end

        def kind_of(receiver)
          self.class.new(receiver, records:, implicit_source:).kind
        end

        def local_kind
          value = RuboCop::Callbacksystems::Execution::LocalValue.new(node)
          if (call = value.binding_call)
            binding = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
            :adapter if binding.method?(:with_connection) && source_of(binding.receiver).known?
          else
            kind_of(value.expression)
          end
        end

        class Source
          include RuboCop::Callbacksystems::Helpers
          include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

          def initialize(receiver, records:, implicit_source:)
            @receiver = receiver
            @records = records
            @implicit_source = implicit_source
          end

          def known?
            pool? || records.active_record_connection_source?(expression)
          end

          def pool?
            if (pool = pool_call) && pool.arguments.empty?
              case pool.operation
              when CONNECTION_POOL_ACCESSOR then active_record_pool?(pool)
              when ADAPTER_POOL_ACCESSOR then Connection.new(pool.receiver, records:, implicit_source:).kind == :adapter
              end
            end
          end

          private
            attr_reader :receiver, :records, :implicit_source

            def pool_call
              RuboCop::Callbacksystems::Methods::ReflectiveCall.of(expression)
            end

            def expression
              @expression ||= RuboCop::Callbacksystems::Execution::LocalValue.resolve(receiver)
            end

            def active_record_pool?(pool)
              (pool.on_self? && implicit_source&.call(expression)) ||
                records.active_record_connection_source?(pool.receiver)
            end
        end
    end

    class Query
      include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

      BLOCK_QUERIES = %i[ filter filter_map map select ] | BATCH_METHODS
      METHODS = QUERIES | BLOCK_QUERIES
      ARRAY_READERS = %i[
        any? blank? each empty? filter filter_map ids include? length load load_async many? map
        none? one? present? select size sole take! to_a to_ary
      ] | POSITIONAL_FINDERS.excluding(:find)

      def initialize(invocation, origin)
        @invocation = invocation
        @origin = origin
      end

      def runs?
        case origin&.kind
        when :class, :relation, :collection then terminal_query?
        when :loaded_relation then terminal_query? && ARRAY_READERS.exclude?(invocation.operation)
        when :record then invocation.method?(:reload)
        end
      end

      private
        attr_reader :invocation, :origin

        def terminal_query?
          BLOCK_QUERIES.exclude?(invocation.operation) || invocation.with_block?
        end
    end

    class Reference
      include RuboCop::Callbacksystems::Helpers
      include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

      def initialize(node, records:)
        @node = node
        @records = records
      end

      def assigns_collection?(selector)
        if (record = origin) && record.kind == :record
          !new_record?(node) && records.model_for(record.model).associations.any? { it.collection_writer?(selector) }
        else
          false
        end
      end

      def origin
        case node&.type
        when :const then record_origin
        when :send, :csend then call_origin
        when :lvar then local_origin
        when :ivar then origin_of(InstanceValue.new(node).expression)
        end
      end

      private
        attr_reader :node, :records

        def record_origin
          Origin.new(model: node, kind: :class) if records.active_record_class_of(node)
        end

        def call_origin
          invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
          if (receiver = origin_of(invocation.receiver))
            Call.new(invocation, receiver, records:).origin || association_origin(receiver, invocation:)
          end
        end

        def origin_of(expression)
          self.class.new(expression, records:).origin
        end

        def association_origin(receiver, invocation:)
          if receiver.kind == :record && invocation.arguments.empty?
            association = records.model_for(receiver.model).associations.find { it.name == invocation.operation }
            Origin.new(model: nil, kind: association.kind) if association
          end
        end

        def local_origin
          value = RuboCop::Callbacksystems::Execution::LocalValue.new(node)
          origin_of(value.expression) || block_origin(value.binding_call)
        end

        def block_origin(call)
          if call
            invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
            if (receiver = origin_of(invocation.receiver))
              kind = block_result_kind(invocation.operation, receiver.kind)
              Origin.new(model: receiver.model, kind:) if kind
            end
          end
        end

        def block_result_kind(method_name, receiver_kind)
          if %i[ tap then yield_self ].include?(method_name)
            receiver_kind
          elsif method_name == :each && %i[ relation loaded_relation collection batch ].include?(receiver_kind)
            :record
          else
            records.batch_yield_kind_of(method_name, receiver_kind:)
          end
        end

        def new_record?(expression)
          if expression.lvar_type?
            value = RuboCop::Callbacksystems::Execution::LocalValue.new(expression).unmodified_expression(through: node)
            value && new_record?(value)
          elsif expression.ivar_type?
            new_record?(InstanceValue.new(expression).expression)
          elsif expression.call_type?
            invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(expression)
            RECORD_CONSTRUCTORS.include?(invocation.operation) && !invocation.with_block?
          end
        end
    end

    # A same-instance assignment carries its value only while no intervening expression can write it again.
    class InstanceValue
      include RuboCop::Callbacksystems::Helpers

      def initialize(read)
        @read = read
        @definition = enclosing_method_of(read)
      end

      def expression
        if definition && self_preserved_between?(read, boundary: definition)
          preceding_writes.first&.then { assigned_value(it) }
        end
      end

      private
        attr_reader :read, :definition

        def preceding_writes
          Enumerator.produce(read, &:parent).lazy.take_while { !execution_boundary?(it) }
            .filter_map do |expression|
              RuboCop::Callbacksystems::Execution::PrecedingExpressions.new(expression).last_matching { changes_value?(it) }
            end
        end

        def execution_boundary?(node)
          node.equal?(definition) || node.parent.ensure_type? || repeated_execution_scope?(node.parent)
        end

        def changes_value?(expression)
          RuboCop::Callbacksystems::Execution::Immediate.new(expression, follow_conditions: true).any? do |node|
            assignment?(node) || node.type?(:send, :csend, :super, :zsuper, :yield)
          end
        end

        def assignment?(node)
          node.ivasgn_type? && node.name == read.name
        end

        def assigned_value(entry)
          entry.expression.expression if !entry.optional? && assignment?(entry.expression)
        end
    end

    class Call
      include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

      ARRAY_QUERY_METHODS = %i[ ids pluck to_a to_ary find_by_sql ]

      def initialize(invocation, receiver, records:)
        @invocation = invocation
        @receiver = receiver
        @records = records
      end

      def origin
        if relation_receiver?
          query_origin
        elsif receiver.kind == :where_chain && invocation.method?(:associated, :missing, :not)
          derived(:relation)
        elsif receiver.kind == :record && invocation.method?(:reload)
          receiver
        end
      end

      private
        attr_reader :invocation, :receiver, :records

        def relation_receiver?
          RELATION_RECEIVERS.include?(receiver.kind)
        end

        def query_origin
          if where_chain?
            derived(:where_chain)
          elsif batch_enumerator?
            derived(:batch_enumerator)
          elsif invocation.method?(:load, :load_async, :reload)
            derived(:loaded_relation)
          elsif RELATION_BUILDERS.include?(invocation.operation) && !block_given_to_select?
            derived(:relation)
          else
            finder_origin
          end
        end

        def where_chain?
          invocation.method?(:where) && invocation.arguments.empty?
        end

        def derived(kind)
          Origin.new(model: receiver.model, kind:)
        end

        def batch_enumerator?
          invocation.method?(:in_batches) && !invocation.with_block?
        end

        def block_given_to_select?
          invocation.method?(:select) && invocation.with_block?
        end

        def finder_origin
          if record_result?
            derived(:record)
          elsif array_result?
            derived(:array)
          end
        end

        def record_result?
          (RECORD_BUILDERS.include?(invocation.operation) && single_record_builder?) ||
            (POSITIONAL_FINDERS.include?(invocation.operation) && single_finder?)
        end

        def single_record_builder?
          !bulk_create?
        end

        def bulk_create?
          CREATE_METHODS.include?(invocation.operation) && argument_value_of(invocation.first_argument)&.array_type?
        end

        def argument_value_of(argument)
          RuboCop::Callbacksystems::Execution::LocalValue.resolve(argument) || argument
        end

        def single_finder?
          if invocation.method?(:find)
            invocation.arguments.one? && single_id?(invocation.first_argument)
          else
            invocation.arguments.empty?
          end
        end

        def single_id?(argument)
          value = argument_value_of(argument)
          value.array_type? ? composite_id?(value) : scalar_id?(value)
        end

        def composite_id?(argument)
          records.model_for(receiver.model).composite_key_size == argument.children.size &&
            argument.children.all? { scalar_id?(argument_value_of(it)) }
        end

        def scalar_id?(argument)
          argument.type?(:int, :str, :lvar, :send, :csend) && !records.array_receiver?(argument)
        end

        def array_result?
          bulk_create? || invocation.method?(*ARRAY_QUERY_METHODS) ||
            (invocation.method?(:find) && !invocation.with_block?) || limited_finder?
        end

        def limited_finder?
          invocation.method?(:first, :last, :take) && invocation.arguments.one? && invocation.first_argument.int_type?
        end
    end
end

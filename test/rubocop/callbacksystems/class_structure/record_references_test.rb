require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::RecordReferencesTest < HelpersTestCase
  test "active_record_class_method_of reads the current singleton definition from a model" do
    source = processed_source("class Order < ApplicationRecord; def self.snapshot = :ok; end; Order.snapshot")
    references = references_for(source)
    call = source.ast.children.last

    assert_equal :ok, references.active_record_class_method_of(call.receiver, name: :snapshot, at: call).body.value
  end

  test "active_record_class_method_of reads singleton definitions in a literal model class factory" do
    source = processed_source <<~RUBY
      Order = Class.new(ApplicationRecord) do
        def self.snapshot = :created
      end
      Order.snapshot
    RUBY
    call = source.ast.children.last

    references = references_for(source)

    assert_equal :created, references.active_record_class_method_of(call.receiver, name: :snapshot, at: call).body.value
  end

  test "model_for reuses the same model analysis for a reference" do
    source = processed_source("class Order < ActiveRecord::Base; end; Order")
    references = references_for(source)
    reference = source.ast.children.last

    assert_same references.model_for(reference), references.model_for(reference)
    assert_equal "Order", references.model_for(reference).name
  end

  test "calls_in finds immediate model calls matching the given methods" do
    source = processed_source <<~RUBY
      class Order < ApplicationRecord; end

      def work
        Order.where(open: true).count
        Search.count
        -> { Order.count }
      end
    RUBY
    references = references_for(source)
    body = source.ast.each_node(:def).first.body

    assert_equal [ "Order.where(open: true).count" ], references.calls_in(body, methods: [ :count ]).map(&:source)
  end

  test "calls_in distinguishes batched records from arrays and restores relation evidence after where chains" do
    source = processed_source <<~RUBY
      class Order < ApplicationRecord; end

      def backfill
        Order.find_in_batches { |batch| batch.each { |record| record.save! } }
        Order.find_in_batches { |batch| batch.map { |record| record.save! } }
        Order.first.find_each { |fake| fake.save! }
        Order.first.each { |fake| fake.save! }
        unrelated.each { |fake| fake.save! }
        Order.where.associated(:line).delete_all
        Order.where.unrecognized.delete_all
        Order.where.select { |order| order }.delete_all
        Order.all.select(&:active?).delete_all
        Order.first.reload.save!
        Order.create!([{ title: "one" }]).delete(:key)
      end
    RUBY
    references = references_for(source)
    body = source.ast.each_node(:def).first.body
    writes = references.calls_in(body, methods: %i[ save! delete_all delete ])

    assert_equal [ "record.save!", "Order.where.associated(:line).delete_all", "Order.first.reload.save!" ],
      writes.map(&:source)
  end

  test "calls_in distinguishes local lists of ids from scalar finder arguments" do
    source = processed_source <<~RUBY
      class Order < ApplicationRecord; end

      def backfill(fallback)
        ids = [1, 2]
        order_ids = ids
        id = 3
        Order.find(order_ids).delete(other)
        Order.find(id).delete
        Order.find(fallback).delete
      end
    RUBY
    references = references_for(source)
    body = source.ast.each_node(:def).first.body

    assert_equal [ "Order.find(id).delete", "Order.find(fallback).delete" ],
      references.calls_in(body, methods: [ :delete ]).map(&:source)
  end

  test "batch_write_of recognizes a symbol sent to the record or relation yielded by a batch" do
    source = processed_source <<~RUBY
      class Order < ApplicationRecord; end
      Order.find_each(&:destroy!)
      Order.in_batches(&:delete_all)
      Order.find_in_batches(&:clear)
      Other.find_each(&:destroy!)
      Order.in_batches.each(&:delete_all)
      Order.in_batches.each_record(&:destroy!)
      Order.all.each_record(&:destroy!)
      Other.each(&:delete_all)
    RUBY
    references = references_for(source)
    calls = source.ast.children.drop(1).map { RuboCop::Callbacksystems::Methods::ReflectiveCall.new(it) }

    assert_equal [ :destroy!, :delete_all, nil, nil, :delete_all, :destroy!, nil, nil ],
      calls.map { references.batch_write_of(it) }
    assert_nil references.batch_write_of(calls.first, methods: [ :delete_all ])
  end

  test "batch_yield_kind_of reads the kind yielded by a relation or batch enumerator" do
    references = references_for(processed_source("class Order < ApplicationRecord; end"))

    assert_equal :record, references.batch_yield_kind_of(:find_each, receiver_kind: :relation)
    assert_equal :relation, references.batch_yield_kind_of(:each, receiver_kind: :batch_enumerator)
    assert_equal :record, references.batch_yield_kind_of(:each_record, receiver_kind: :batch_enumerator)
    assert_nil references.batch_yield_kind_of(:each, receiver_kind: :array)
  end

  test "array_receiver? reads arrays returned by Active Record finders and lookups" do
    source = processed_source <<~RUBY
      class Order < ApplicationRecord; end
    RUBY
    references = references_for(source)

    [ "Order.find(Order.ids)", "Order.find(Order.pluck(:id))", "Order.find(1, 2)", "Order.first(2)",
      "Order.last(0)", "Order.take(2)", "Order.all.to_a" ].each do |expression|
      assert references.array_receiver?(processed_source(expression).ast), expression
    end
    [ "Order.first", "Order.find(1)", "Order.find(params[:id])", "Order.all.find(&:ready?)",
      "Other.find(1, 2)" ].each do |expression|
      assert_not references.array_receiver?(processed_source(expression).ast), expression
    end
  end

  test "active_record_connection_source? accepts the framework base and models that inherit it" do
    source = processed_source <<~RUBY
      class Order < ActiveRecord::Base; end
      ActiveRecord::Base
      Order
      Order.all
      Order.first
    RUBY
    references = references_for(source)
    _, framework, model, relation, record = source.ast.children

    assert references.active_record_connection_source?(framework)
    assert references.active_record_connection_source?(model)
    assert references.active_record_connection_source?(relation)
    assert_not references.active_record_connection_source?(record)
  end

  test "active_record_receiver? recognizes models, relations, and records" do
    source = processed_source <<~RUBY
      class Order < ApplicationRecord
      end

      class Document
      end
    RUBY
    references = references_for(source)

    %w[ Order Order.all Order.first ].each do |expression|
      assert references.active_record_receiver?(processed_source(expression).ast)
    end
    assert_not references.active_record_receiver?(processed_source("Document.where(active: true).first").ast)
    assert_not references.active_record_receiver?(processed_source("Order.title").ast)
    assert_not references.active_record_receiver?(nil)
  end

  test "active_record_receiver? follows ordinary same-instance assignments that precede a read" do
    source = processed_source <<~RUBY
      class Order < ApplicationRecord; end

      def work
        @order = Order.find(1)
        status = "closed"
        @order.update_columns(status:)
        items.each do |id|
          @selected = Order.find(id)
          @selected.update_columns(status:)
        end
      end
    RUBY
    references = references_for(source)
    receivers = source.ast.each_node(:ivar).to_a

    assert_equal [ true, true ], receivers.map { references.active_record_receiver?(it) }
  end

  test "active_record_receiver? requires a dominating assignment on the same instance" do
    source = processed_source <<~RUBY
      class Order < ApplicationRecord; end

      def work
        @elsewhere.update_columns(status: "closed")

        @changing = Order.first
        @changing = document if closed?
        @changing.update_columns(status: "closed")

        @reset = Order.first
        instance_variable_set(:@reset, document)
        @reset.update_columns(status: "closed")

        @rebound = Order.first
        document.instance_eval { @rebound.update_columns(status: "closed") }

        @outside = Order.first
        items.each { @outside.update_columns(status: "closed") }

        begin
          @possibly_unset = Order.find(1)
        ensure
          @possibly_unset.update_columns(status: "closed")
        end
      end

      @unassigned.count
    RUBY
    references = references_for(source)
    receivers = source.ast.each_node(:ivar).to_a

    assert receivers.none? { references.active_record_receiver?(it) }
  end

  test "active_record_receiver? distinguishes mandatory and optional when match expressions" do
    source = processed_source <<~RUBY
      class Order < ApplicationRecord; end

      def work
        @order = Order.first
        case request_status
        when :ready, @order = Order.first
          @order.update_columns(status: :closed)
        end

        case request_status
        when @order = Order.first, :ready
          @order.update_columns(status: :closed)
        end
      end
    RUBY
    references = references_for(source)
    receivers = source.ast.each_node(:ivar).to_a

    assert_equal [ false, true ], receivers.map { references.active_record_receiver?(it) }
  end

  test "connection_receiver? recognizes Rails adapters and limits implicit adapters to known contexts" do
    source = processed_source <<~RUBY
      ActiveRecord::Base.lease_connection
      ActiveRecord::Base.connection_pool.lease_connection
      Destination.lease_connection
      connection
    RUBY
    references = RuboCop::Callbacksystems::ClassStructure::RecordReferences.new \
      RuboCop::Callbacksystems::ClassStructure::Declarations.new(source.ast, project_index: nil)
    direct, pooled, unrelated, implicit = source.ast.children

    assert references.connection_receiver?(direct)
    assert references.connection_receiver?(pooled)
    assert_not references.connection_receiver?(unrelated)
    assert_not references.connection_receiver?(implicit)
    assert references.connection_receiver?(implicit) { it.equal?(implicit) }
  end

  test "connection_receiver? recognizes connections checked out of a Rails pool" do
    source = processed_source <<~RUBY
      pool = ActiveRecord::Base.connection_pool
      pool.checkout(1)
      ActiveRecord::Base.checkout
      Destination.connection_pool.checkout
      Destination.connect.checkout
    RUBY
    references = RuboCop::Callbacksystems::ClassStructure::RecordReferences.new \
      RuboCop::Callbacksystems::ClassStructure::Declarations.new(source.ast, project_index: nil)
    _, leased, model, unrelated, generic = source.ast.children

    assert references.connection_receiver?(leased)
    assert_not references.connection_receiver?(model)
    assert_not references.connection_receiver?(unrelated)
    assert_not references.connection_receiver?(generic)
  end

  test "connection_receiver? requires evidence for a pool on implicit self" do
    source = processed_source("connection_pool.checkout")
    references = references_for(source)

    assert_not references.connection_receiver?(source.ast)
    assert references.connection_receiver?(source.ast) { it.equal?(source.ast.receiver) }
  end

  test "native_connection_receiver? follows raw connections only from recognized adapters" do
    source = processed_source <<~RUBY
      client = connection.raw_connection
      client
      ActiveRecord::Base.lease_connection
      connector.raw_connection
    RUBY
    references = RuboCop::Callbacksystems::ClassStructure::RecordReferences.new \
      RuboCop::Callbacksystems::ClassStructure::Declarations.new(source.ast, project_index: nil)
    _, client, adapter, unrelated = source.ast.children

    assert references.native_connection_receiver?(client) { it.method?(:connection) }
    assert_not references.native_connection_receiver?(client)
    assert_not references.native_connection_receiver?(adapter)
    assert_not references.native_connection_receiver?(unrelated)
  end

  test "queries_in distinguishes execution from a loaded collection, scope, or unconsumed batch" do
    source = processed_source <<~RUBY
      class Account < ApplicationRecord; end

      def deliver
        loaded = Account.all.load
        loaded.size
        loaded.count
        loaded.where(open: true).size
        Account.all.where(open: true)
        Account.first.custom_predicate
        Account.first.size
        Account.first.reload
        Account.find_each
        Account.all.select(&:active?)
        Account.where(open: true).select { it.active? }
        Account.in_batches(of: 20) { |batch| transmit(batch) }
        Account.where(active: true).ids
        array.async_count
      end
    RUBY
    references = references_for(source)
    body = source.ast.each_node(:def).first.body

    assert_equal %i[ load count size first first reload first select select in_batches ids ],
      references.queries_in(body).map(&:method_name)
  end

  test "queries_in can stop at an exit from the current block" do
    source = processed_source <<~RUBY
      class Account < ApplicationRecord; end

      deliver do
        next Account.first
        Account.count
      end
    RUBY
    references = references_for(source)
    body = source.ast.each_node(:block).first.body

    assert_equal %i[ first count ], references.queries_in(body).map(&:method_name)
    assert_equal [ :first ], references.queries_in(body, follow_next: true).map(&:method_name)
  end

  test "association_write? requires a declared collection or attachment on a model instance" do
    source = processed_source <<~RUBY
      class Order < ApplicationRecord
        has_many
        has_many :lines
        belongs_to :customer
        has_one_attached :invoice
      end

      def work
        Order.first.lines.clear
        Order.first.customer.clear
        Order.lines.clear
        Order.all.clear
        Order.first(2).clear
        Order.first.invoice.attach(receipt)
        Order.first.invoice.attached?
        Order.first.invoice.clear
        Order.first.lines.purge
        Order.create!.lines.clear
        Order.first.lines.push(line)
      end
    RUBY
    references = references_for(source)
    expressions = source.ast.each_node(:def).first.body.children

    assert_equal [ true, false, false, false, false, true, false, false, false, true, true ],
      expressions.map { references.association_write?(it) }
  end

  test "association_write? distinguishes fresh and persisted records assigned to instance variables" do
    source = processed_source <<~RUBY
      class Order < ApplicationRecord
        has_many :lines
      end

      def replace(lines)
        @fresh = Order.new
        @fresh.lines = lines
        @persisted = Order.find(1)
        @persisted.lines = lines
      end
    RUBY
    references = references_for(source)
    writes = source.ast.each_node(:send).select { it.method?(:lines=) }

    assert_equal [ false, true ], writes.map { references.association_write?(it) }
  end

  private
    def references_for(source)
      declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(source.ast, project_index: nil)

      RuboCop::Callbacksystems::ClassStructure::RecordReferences.new(declarations)
    end
end

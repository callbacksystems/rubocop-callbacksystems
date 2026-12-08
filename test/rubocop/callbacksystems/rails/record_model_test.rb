require "test_helper"

class RuboCop::Callbacksystems::Rails::RecordModelTest < HelpersTestCase
  test "name resolves the model inside a namespace" do
    model = model_from <<~RUBY
      module Store
        class Order < ActiveRecord::Base; end
        Order
      end
    RUBY

    assert_equal "Store::Order", model.name
    assert_nil model_from("class Order; end; Order").name
  end

  test "associations reads inherited declarations and both collection setters" do
    model = model_from <<~RUBY
      module HasItems
        extend ActiveSupport::Concern
        included { has_many :items, class_name: "Store::Item" }
      end

      class BaseOrder < ActiveRecord::Base
        include HasItems
      end

      class Order < BaseOrder
        belongs_to :owner
        has_many :deliveries
      end
      Order
    RUBY
    owner, deliveries, items = model.associations

    assert_equal [ "Owner", "Delivery", "Store::Item" ], [ owner, deliveries, items ].map(&:class_name)
    assert_not owner.collection_writer?(:owner=)
    assert items.collection_writer?(:items=)
    assert items.collection_writer?(:item_ids=)
    assert_not items.collection_writer?(:owner=)
  end

  test "composite_key_size distinguishes a declared tuple from a scalar" do
    composite = model_from <<~RUBY
      class Order < ActiveRecord::Base
        self.primary_key = %i[ store_id order_id ]
      end
      Order
    RUBY
    scalar = model_from <<~RUBY
      class Order < ActiveRecord::Base
        self.primary_key = :reference
      end
      Order
    RUBY

    assert_equal 2, composite.composite_key_size
    assert_nil scalar.composite_key_size
  end

  test "without_default_scope? requires known ancestry with no default scope registration or override" do
    assert model_from("class Order < ActiveRecord::Base; end; Order").without_default_scope?
    assert_not model_from("class Order < ApplicationRecord; end; Order").without_default_scope?
    assert_not model_from("class Order < ActiveRecord::Base; include Owner; end; Order").without_default_scope?
    assert_not model_from(<<~RUBY).without_default_scope?
      class Order < ActiveRecord::Base
        def self.default_scope = all
      end
      Order
    RUBY
    assert_not model_from(<<~RUBY).without_default_scope?
      class BaseOrder < ActiveRecord::Base
        default_scope { where(active: true) } if configure_defaults?
      end

      class Order < BaseOrder; end
      Order
    RUBY
  end

  test "without_default_scope? leaves an included module with a custom hook uncertain" do
    assert_not model_from(<<~RUBY).without_default_scope?
      module Owner
        def self.included(model)
          model.class_eval { default_scope { where(active: true) } }
        end
      end

      class Order < ActiveRecord::Base
        include Owner
      end

      Order
    RUBY
  end

  test "without_default_scope? leaves models without a complete named hierarchy unresolved" do
    assert_not model_from("class Order; end; Order").without_default_scope?
    assert_not model_from("Order = Class.new(ActiveRecord::Base); Order").without_default_scope?
  end

  test "without_default_scope? returns the same result when reused for another scope" do
    unscoped = model_from("class Order < ActiveRecord::Base; end; Order")
    scoped = model_from("class Order < ActiveRecord::Base; default_scope { all }; end; Order")

    2.times do
      assert unscoped.without_default_scope?
      assert_not scoped.without_default_scope?
    end
  end

  private
    def model_from(source)
      ast = processed_source(source).ast
      declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
      reference = ast.each_node(:const).to_a.last
      RuboCop::Callbacksystems::Rails::RecordModel.new(reference, declarations:)
    end
end

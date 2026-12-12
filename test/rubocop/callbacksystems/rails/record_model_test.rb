require "test_helper"

class RuboCop::Callbacksystems::Rails::RecordModelTest < HelpersTestCase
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

  test "associated_model_of resolves a nested name and respects a rooted class name" do
    model = model_from <<~RUBY
      class Entry < ApplicationRecord; end

      module Library
        class Entry < ApplicationRecord; end

        class Catalog < ApplicationRecord
          has_many :entries
          has_many :shared_entries, class_name: "::Entry"
          has_many :external_entries, class_name: provider_class
          has_many :archived_entries, through: :archives, source: :entry
          belongs_to :subject, polymorphic: true
        end
        Catalog
      end
    RUBY

    targets = model.associations.map { model.associated_model_of(it) }

    assert_equal [ "Entry", "Entry", nil, nil, nil ], targets.map { it&.source }
    assert_equal [ "Library", nil ], targets.first(2).map { it.each_ancestor(:module).first&.identifier&.source }
  end

  test "enum_scope? recognizes declared scopes with literal affixes and an earlier model constant" do
    model = model_from <<~RUBY
      class Entry < ApplicationRecord
        FORMATS = { print: 0, digital: 1 }
        enum :format, FORMATS, prefix: true
        enum :audience, %i[ internal external ], suffix: :access
        enum :status, %i[ accepted denied ], scopes: false
      end
      Entry
    RUBY

    assert model.enum_scope?(:format_digital)
    assert model.enum_scope?(:not_format_print)
    assert model.enum_scope?(:internal_access)
    assert_not model.enum_scope?(:digital)
    assert_not model.enum_scope?(:accepted)
  end

  test "enum_scope? leaves opaque options, unknown values and overridden scopes alone" do
    model = model_from <<~RUBY
      class Entry < ApplicationRecord
        GENRES = %i[ mystery ]
        enum :format, { print: 0, digital: 1 }, **settings
        enum :audience, CONFIGURED_VALUES
        enum :genre, Catalog::GENRES
        enum field_name, %i[ hidden ]
        enum :status, %i[ accepted denied ]

        def self.accepted = []
      end
      Entry
    RUBY

    assert_empty %i[ digital public mystery hidden accepted ].select { model.enum_scope?(it) }
    assert model.enum_scope?(:denied)
  end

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

require "test_helper"

class RuboCop::Callbacksystems::Rails::Validation::ModelTest < HelpersTestCase
  test "validation recognizes Rails validation ancestry and rejects a homonymous macro" do
    ast = processed_source(<<~RUBY).ast
      class Contact < ApplicationRecord
      end

      module Checks
        include ActiveModel::Validations
      end

      class Form
        include Checks
      end

      class Step
        def self.validate(name)
          @check = name
        end
      end
    RUBY
    record, _, form, step = ast.children
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)

    assert_instance_of RuboCop::Callbacksystems::Rails::ModelValidation, validation_of(record, declarations:)
    assert_instance_of RuboCop::Callbacksystems::Rails::ModelValidation, validation_of(form, declarations:)
    assert_nil validation_of(step, declarations:)
  end

  test "scalar_attribute? requires a built-in cast and the generated reader" do
    owner = processed_source(<<~RUBY).ast
      class Contact < ApplicationRecord
        attribute :name, :string
        attribute :roles, :string, array: true
        attribute :state, :string
        attribute :account, custom_type
        attribute :note, :string
        attribute :message, :string
        attribute :label, :string
        attribute :theme, :string

        serialize :state
        def note = []
        alias message note
        attr_accessor :label
        store_accessor :config, :theme
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(owner, project_index: nil)
    model = RuboCop::Callbacksystems::Rails::Validation::Model.new(owner, declarations:)

    assert model.scalar_attribute?(:name)
    %i[ roles state note message label theme account missing ].each do |attribute|
      assert_not model.scalar_attribute?(attribute), attribute.to_s
    end
  end

  test "default_attribute_reader? considers instance overrides from model ancestry" do
    source = <<~RUBY
      module Checks
        def custom_reader(attribute) = "raw"
        alias read_attribute_for_validation custom_reader
      end

      class Contact < ApplicationRecord
        include Checks
      end
    RUBY
    ordinary = source.sub("  include Checks", "")
    dynamic = source.sub \
      "alias read_attribute_for_validation custom_reader", "define_method(:read_attribute_for_validation) { |key| key }"

    assert_not default_attribute_reader_in?(source)
    assert_not default_attribute_reader_in?(dynamic)
    assert default_attribute_reader_in?(ordinary)
    assert default_attribute_reader_in?(dynamic.sub("define_method", "define_singleton_method"))
  end

  test "default_attribute_reader? allows the implementation bundled with Rails" do
    source = "class Contact; def read_attribute_for_validation(attribute) = attribute; end"
    path = File.join(Gem.loaded_specs.fetch("activemodel").full_gem_path, "lib/active_model/validations.rb")
    owner = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path).ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(owner, project_index: nil)

    assert RuboCop::Callbacksystems::Rails::Validation::Model.new(owner, declarations:).default_attribute_reader?
  end

  test "default_attribute_reader? disregards reader definitions on the model class itself" do
    source = <<~RUBY
      module Checks
        extend ActiveSupport::Concern

        class_methods do
          def read_attribute_for_validation(key) = key
        end
      end

      class Contact < ApplicationRecord
        include Checks
      end
    RUBY

    assert default_attribute_reader_in?(source)
    assert_not default_attribute_reader_in?(source.sub("class_methods do", "included do"))
    assert default_attribute_reader_in?(source.sub("class_methods do", "other.class_eval do"))
  end

  test "default_attribute_reader? uses the final names of delegated readers" do
    source = <<~RUBY
      module Checks
        delegate :read_attribute_for_validation, to: :snapshot
      end

      class Contact < ApplicationRecord
        include Checks
      end
    RUBY
    reflective = source.sub("delegate ", "public_send(:delegate, ").sub(":snapshot", ":snapshot)")

    assert_not default_attribute_reader_in?(source)
    assert_not default_attribute_reader_in?(reflective)
    assert_not default_attribute_reader_in?(source.sub("to: :snapshot", "to: :snapshot, prefix: settings"))
    assert default_attribute_reader_in?(source.sub("to: :snapshot", "to: :snapshot, prefix: true"))
  end

  private
    def validation_of(owner, declarations:)
      RuboCop::Callbacksystems::Rails::Validation::Model.new(owner, declarations:).validation
    end

    def default_attribute_reader_in?(source)
      root = processed_source(source).ast
      declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
      model = RuboCop::Callbacksystems::Rails::Validation::Model.new(root.children.last, declarations:)
      model.default_attribute_reader?
    end
end

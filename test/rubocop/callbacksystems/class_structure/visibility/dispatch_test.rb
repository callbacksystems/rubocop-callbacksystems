require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::Visibility::DispatchTest < HelpersTestCase
  include TemporaryProject

  test "customized? scopes a mutation of a singleton class to the class it belongs to" do
    ast = processed_source(<<~RUBY).ast
      class Order
      end

      class Invoice
      end

      class << Order.singleton_class
        alias private observe
      end

      def (Order.singleton_class).public = observe

      Invoice.singleton_class.define_singleton_method(:protected) { observe }
    RUBY
    order, invoice, = ast.children
    dispatch = dispatch_for(ast)

    assert dispatch.customized?(:private, owner: order)
    assert dispatch.customized?(:public, owner: order)
    assert_not dispatch.customized?(:protected, owner: order)
    assert_not dispatch.customized?(:private, owner: invoice)
    assert dispatch.customized?(:protected, owner: invoice)
  end

  test "customized? reads modifications to lexical self in a singleton class" do
    ast = processed_source(<<~RUBY).ast
      class Order
        class << self
          def self.private = observe

          define_singleton_method(:protected) { observe }

          class << self
            alias public observe
          end
        end
      end

      class Invoice
        class << self
          class Nested
            def self.private = observe
          end
        end
      end
    RUBY
    order, invoice = ast.children
    dispatch = dispatch_for(ast)

    assert dispatch.customized?(:private, owner: order)
    assert dispatch.customized?(:protected, owner: order)
    assert dispatch.customized?(:public, owner: order)
    assert_not dispatch.customized?(:private, owner: invoice)
  end

  test "customized? finds lexical singleton mutations in separate files without a singleton_class call" do
    owners = create_file "lib/owners.rb", "class Order; end; class Invoice; end"
    direct = create_file "lib/order_visibility.rb", <<~RUBY
      class Order
        class << self
          def self.private = observe
        end
      end
    RUBY
    installed = create_file "lib/order_modifier.rb", <<~RUBY
      class << Order
        define_singleton_method(:protected) { observe }
      end
    RUBY
    nested = create_file "lib/order_singleton.rb", <<~RUBY
      class << Order
        class << self
          alias public observe
        end
      end
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ owners, direct, installed, nested ])
    root = RuboCop::ProcessedSource.new(File.read(owners), RUBY_VERSION.to_f, owners).ast
    order, invoice = root.children
    dispatch = dispatch_for(root, project_index: index)

    assert dispatch.customized?(:private, owner: order)
    assert dispatch.customized?(:protected, owner: order)
    assert dispatch.customized?(:public, owner: order)
    assert_not dispatch.customized?(:private, owner: invoice)
  end

  test "customized? reads the methods contributed by a module extended onto the eigenclass" do
    owners = create_file "lib/owners.rb", "class Order; end; class Invoice; end"
    extension = create_file "lib/order_visibility.rb", <<~RUBY
      class << Order
        extend Visibility
      end
    RUBY
    modifiers = create_file "lib/visibility.rb", <<~RUBY
      module Visibility
        def observe = track

        alias private observe
        def public = observe
      end
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ owners, extension, modifiers ])
    root = RuboCop::ProcessedSource.new(File.read(owners), RUBY_VERSION.to_f, owners).ast
    order, invoice = root.children
    dispatch = dispatch_for(root, project_index: index)

    assert dispatch.customized?(:private, owner: order)
    assert dispatch.customized?(:public, owner: order)
    assert_not dispatch.customized?(:protected, owner: order)
    assert_not dispatch.customized?(:private, owner: invoice)
  end

  test "customized? treats an unresolved mixin on the eigenclass as a possible override" do
    owners = create_file "lib/order.rb", "class Order; end"
    extension = create_file "lib/order_visibility.rb", <<~RUBY
      class << Order
        send(:extend, chosen_visibility)
      end
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ owners, extension ])
    root = RuboCop::ProcessedSource.new(File.read(owners), RUBY_VERSION.to_f, owners).ast

    assert dispatch_for(root, project_index: index).customized?(:private, owner: root)
  end

  private
    def dispatch_for(root, project_index: nil)
      declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index:)
      core_changes = RuboCop::Callbacksystems::ClassStructure::CoreMethodChanges.new(declarations)
      RuboCop::Callbacksystems::ClassStructure::Visibility::Dispatch
        .new(declarations, project_index:, root:, core_changes:)
    end
end

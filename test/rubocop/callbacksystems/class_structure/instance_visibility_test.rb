require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::InstanceVisibilityTest < HelpersTestCase
  test "public? uses the last matching named visibility in ordered reopenings" do
    ast = processed_source(<<~RUBY).ast
      class Receipt
        private def receipt = self
        def ready? = true
      end

      class Receipt
        public :receipt
      end

      class Receipt
        protected :ready?
      end
    RUBY
    receipt, ready = ast.each_node(:def).to_a
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
    lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new([ ast.children.first ], declarations:)

    assert RuboCop::Callbacksystems::ClassStructure::InstanceVisibility.new(receipt, lookup:).public?
    assert_not RuboCop::Callbacksystems::ClassStructure::InstanceVisibility.new(ready, lookup:).public?
  end
end

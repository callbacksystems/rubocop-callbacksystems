require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::CoreMethodChangesTest < HelpersTestCase
  test "changes? reads aliases and reflective changes only for the core owners" do
    ast = processed_source(<<~RUBY).ast
      class Module
        alias singleton_method_added track_method
        public :private
      end

      class Class
        alias_method :inherited, :track_inheritance
      end

      class Unrelated
        alias method_added track_method
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
    changes = RuboCop::Callbacksystems::ClassStructure::CoreMethodChanges.new(declarations)

    assert changes.changes?(:singleton_method_added)
    assert changes.changes?(:inherited)
    assert_not changes.changes?(:method_added, :private)
  end
end

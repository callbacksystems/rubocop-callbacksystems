require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::SingletonInstallationsTest < HelpersTestCase
  test "named resolves the class and its loaded ancestors in dispatch order" do
    root = processed_source(<<~RUBY).ast
      class Parent
        def self.configure = :parent
      end

      class Child < Parent
        def self.configure = :child
        configure
      end
    RUBY
    owner = root.children.last
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    installations = RuboCop::Callbacksystems::ClassStructure::SingletonInstallations.new \
      owner, declarations:, at: owner.body.children.last

    assert_equal %i[ child parent ], installations.named(:configure).map { it.definition.body.value }.to_a
    assert_empty installations.named(:unknown).to_a
  end
end

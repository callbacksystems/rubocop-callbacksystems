require "test_helper"

class RuboCop::Callbacksystems::Methods::ModuleFunctionsTest < HelpersTestCase
  test "definitions tracks mode enabled through an alias chain and reset by a visibility section" do
    owner = processed_source(<<~RUBY).ast
      module Pricing
        class << self
          alias publish module_function
          alias export publish
        end

        def discount = :instance
        method(:export).call
        def rate = :export
        public
        def fee = :instance
      end
    RUBY

    assert_equal [ :rate ], functions_of(owner).definitions.map(&:method_name)
  end

  test "declaration? recognizes named copies through an alias on the defining module" do
    owner = processed_source(<<~RUBY).ast
      module Pricing
        singleton_class.alias_method :publish, :module_function
        self.publish :price
        Other.publish :price
      end
    RUBY
    named_copy, unrelated = owner.body.children.last(2)

    assert functions_of(owner).declaration?(named_copy)
    assert_not functions_of(owner).declaration?(unrelated)
  end

  private
    def functions_of(owner)
      RuboCop::Callbacksystems::Methods::ModuleFunctions.new(owner)
    end
end

require "test_helper"

class RuboCop::Callbacksystems::Methods::StatementDefinitionsTest < HelpersTestCase
  test "accessor_names_of describes readers and writers installed by Ruby macros" do
    source = processed_source(<<~RUBY).ast
      attr_reader :title
      attr_writer :author
      public_send(:attr_accessor, "price")
      attr_reader *names
    RUBY
    readers, writers, accessors, unknown = source.children.map do |call|
      invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
      RuboCop::Callbacksystems::Methods::StatementDefinitions.accessor_names_of(invocation)
    end

    assert_equal Set[:title], readers
    assert_equal Set[:author=], writers
    assert_equal Set[:price, :price=], accessors
    assert_nil unknown
  end

  test "names includes both methods declared by an accessor" do
    source = processed_source("attr_accessor :title").ast
    definition = RuboCop::Callbacksystems::Methods::StatementDefinitions.new(source)

    assert_equal Set[:title, :title=], definition.names
  end

  test "names does not assume a method name for a scope call without arguments" do
    source = processed_source("scope").ast
    definition = RuboCop::Callbacksystems::Methods::StatementDefinitions.new(source)

    assert_nil definition.names
  end
end

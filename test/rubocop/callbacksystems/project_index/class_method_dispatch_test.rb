require "test_helper"

class RuboCop::Callbacksystems::ProjectIndex::ClassMethodDispatchTest < ActiveSupport::TestCase
  include TemporaryProject

  test "uncertain? distinguishes explicit Ruby calls from internal calls for visibility changes" do
    dispatch = dispatch_for("class << Class; send(:private, :new); end")

    assert dispatch.uncertain?(:new, receiver: "Class")
    assert_not dispatch.uncertain?(:new, receiver: "Class", public_call: false)
    assert_not dispatch.uncertain?(:allocate, receiver: "Class")
  end

  test "constructor_customized? recognizes a replaced initializer on a created class" do
    dispatch = dispatch_for(<<~RUBY)
      Class.class_eval do
        def initialize(...) = super
      end
    RUBY

    assert dispatch.constructor_customized?(receiver: "Class")
    assert_not dispatch.constructor_customized?(receiver: "Module")
  end

  test "constructor_customized? checks the initializer of a new object rather than the factory itself" do
    dispatch = dispatch_for(<<~RUBY)
      class Class
        def self.initialize(...) = super
      end
    RUBY

    assert_not dispatch.constructor_customized?(receiver: "Class")
  end

  test "constructor_customized? accounts for changes in the factory or the initializer's ancestors" do
    factory = dispatch_for("Class.define_singleton_method(:new) { super }")
    ancestor = dispatch_for("class Class; prepend extensions; end")

    assert factory.constructor_customized?(receiver: "Class")
    assert ancestor.constructor_customized?(receiver: "Class")
  end

  test "constructor_customized? checks inherited application initializers" do
    dispatch = dispatch_for(<<~RUBY)
      class Parent
        def initialize = nil
      end

      class Child < Parent; end
    RUBY

    assert dispatch.constructor_customized?(receiver: "Child")
  end

  test "customized? distinguishes indexed class methods from the core factory" do
    dispatch = dispatch_for(<<~RUBY)
      class Parent
        def self.configure = nil
      end
      class Child < Parent; end
    RUBY

    assert dispatch.customized?(:configure, receiver: "Child")
    assert_not dispatch.customized?(:new, receiver: "Class")
  end

  test "customized? observes methods installed reflectively on the core Class object" do
    dispatch = dispatch_for("::Class.define_singleton_method(:new) { |*arguments| arguments }")

    assert dispatch.customized?(:new, receiver: "Class")
    assert_not dispatch.customized?(:inherited, receiver: "Class")
  end

  private
    def dispatch_for(source)
      file = create_file("lib/factories.rb", source)
      flunk "Expected Rubydex to be available" unless RuboCop::ProjectIndexLoader.available?
      index = RuboCop::ProjectIndexLoader.build_index([ file ])

      RuboCop::Callbacksystems::ProjectIndex::ClassMethodDispatch.for(index)
    end
end

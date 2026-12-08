require "test_helper"

class RuboCop::Callbacksystems::Methods::LegacyKeywordForwardingTest < HelpersTestCase
  test "possible? distinguishes the annotated method name from other methods in the same class" do
    source = <<~RUBY
      class Relay
        def run(*arguments); end
        ruby2_keywords :run
      end
    RUBY

    assert_predicate modes_in(source), :possible?
    assert_not_predicate modes_in(source.sub(":run", ":other")), :possible?
    assert_predicate modes_in(source.sub("ruby2_keywords :run", "send(:ruby2_keywords, :run)")), :possible?
    assert_not_predicate modes_in(source.sub("ruby2_keywords :run", "send(:another_macro, :run)")), :possible?
  end

  test "possible? uses the class and method side for a named annotation" do
    source = <<~RUBY
      class Relay
        def self.run(*arguments); end
        class << self
          ruby2_keywords :run
        end
      end
    RUBY

    assert_predicate modes_in(source), :possible?
    assert_not_predicate modes_in(source.sub("self.run", "run")), :possible?
    assert_not_predicate modes_in(source.sub("class << self", "class Other")), :possible?
  end

  test "possible? resolves a named singleton class to the owner of its method" do
    source = <<~RUBY
      module Accounts
        class Relay
          def self.run(*arguments); end
        end
        class OtherRelay
          def self.run(*arguments); end
        end

        class << Relay
          ruby2_keywords :run
        end
      end
    RUBY
    explicit = source.sub("def self.run", "def Relay.run")

    assert_predicate modes_in(source), :possible?
    assert_predicate modes_in(explicit), :possible?
    assert_not_predicate modes_in(source.sub("class << Relay", "class << OtherRelay")), :possible?
    assert_not_predicate modes_in(source.sub("class << Relay", "class << selected_relay")), :possible?
  end

  test "possible? preserves singleton nesting when its receiver is resolved" do
    source = <<~RUBY
      class Relay
        class << self
          def self.run(*arguments); end
        end
      end

      class << Relay.singleton_class
        ruby2_keywords :run
      end
    RUBY

    assert_predicate modes_in(source), :possible?
    assert_not_predicate modes_in(source.sub("Relay.singleton_class", "Relay")), :possible?
  end

  test "possible? follows the receiver when a class reopens or is named explicitly" do
    source = <<~RUBY
      class Relay
        def self.run(*arguments); end
      end
      Relay.singleton_class.send(:ruby2_keywords, :run)
    RUBY

    assert_predicate modes_in(source), :possible?
    assert_not_predicate modes_in(source.sub("Relay.singleton_class", "other_receiver")), :possible?
    assert_not_predicate modes_in(source.sub("Relay.singleton_class", "Other.singleton_class")), :possible?

    reopened = "class Relay; def run(*arguments); end; end; class Relay; ruby2_keywords :run; end"
    separate = reopened.sub("class Relay; ruby2_keywords", "class Other; ruby2_keywords")

    assert_predicate modes_in(reopened), :possible?
    assert_not_predicate modes_in(separate), :possible?
  end

  test "possible? includes an inline definition or a method alias only for its owner" do
    inline = "class Relay; ruby2_keywords def run(*arguments); end; end"
    aliases = <<~RUBY
      class Relay
        def run(*arguments); end
        alias delegate run
        alias_method :call, :delegate
        ruby2_keywords :call
      end
    RUBY

    assert_predicate modes_in(inline), :possible?
    assert_predicate modes_in(aliases), :possible?
    assert_not_predicate modes_in(aliases.sub("alias delegate run", "alias delegate other")), :possible?
    assert_predicate modes_in(aliases.sub("ruby2_keywords :call", "ruby2_keywords method_name")), :possible?
  end

  test "possible? does not use aliases from another owner" do
    source = <<~RUBY
      class Relay
        def run(*arguments); end
        ruby2_keywords :delegate
      end

      class OtherRelay
        def run(*arguments); end
        alias delegate run
      end
    RUBY

    assert_not_predicate modes_in(source), :possible?
  end

  test "possible? resolves an alias to the implementation installed at its declaration" do
    source = <<~RUBY
      class Relay
        def run(*arguments); end
        alias delegate run
        alias_method :call, :delegate
        def run(*arguments); end
        ruby2_keywords :call
      end
    RUBY
    direct = source.sub("ruby2_keywords :call", "ruby2_keywords :run")

    assert_predicate modes_in(source), :possible?
    assert_not_predicate modes_in(source, index: 1), :possible?
    assert_not_predicate modes_in(direct), :possible?
    assert_predicate modes_in(direct, index: 1), :possible?
  end

  test "possible? retains earlier installations if a replacement is conditional" do
    source = <<~RUBY
      class Relay
        def run(*arguments); end
        if reinstall?
          def run(*arguments); end
        end
        ruby2_keywords :run
      end
    RUBY

    assert_predicate modes_in(source), :possible?
    assert_predicate modes_in(source, index: 1), :possible?
  end

  test "possible? retains a method or alias that may exist when a deferred marker runs" do
    source = <<~RUBY
      class Relay
        def self.mark
          ruby2_keywords :delegate
        end

        def run(*arguments); end
        alias delegate run
      end
    RUBY

    assert_predicate modes_in(source, type: :def), :possible?
    assert_not_predicate modes_in(source.sub("alias delegate run", "alias other run"), type: :def), :possible?
  end

  test "possible? binds a class builder declaration to its own block" do
    source = <<~RUBY
      Relay = Class.new do
        def run(*arguments); end
        ruby2_keywords :run
      end
    RUBY
    separate = source.sub("  ruby2_keywords :run", "end; OtherRelay = Class.new do\n  ruby2_keywords :run")

    assert_predicate modes_in(source), :possible?
    assert_not_predicate modes_in(separate), :possible?
  end

  test "possible? associates a proc annotation with the callable used as its receiver" do
    source = <<~RUBY
      target = ->(*) {}
      other = ->(*) {}
      target.ruby2_keywords
    RUBY

    assert_predicate modes_in(source, type: :block), :possible?
    assert_not_predicate modes_in(source.sub("target.ruby2_keywords", "other.ruby2_keywords"), type: :block), :possible?
  end

  private
    def modes_in(source, type: :any_def, index: 0)
      callable = processed_source(source).ast.each_node(type).to_a.fetch(index)
      RuboCop::Callbacksystems::Methods::LegacyKeywordForwarding.new(callable)
    end
end

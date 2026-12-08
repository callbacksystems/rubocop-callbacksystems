require "test_helper"

class RuboCop::Callbacksystems::Methods::EvaluatedDefinitionsTest < HelpersTestCase
  test "effects_in reads methods installed directly in an existing body" do
    body = processed_source("class Module; alias private observe; end").ast.body

    assert_equal [ :private ], RuboCop::Callbacksystems::Methods::EvaluatedDefinitions.effects_in(body).map(&:name)
  end

  test "effects returns explicit methods, aliases and accessor readers" do
    effects = effects_of <<~RUBY
      Target.class_eval do
        def save
          runtime_change
        end
        def self.singleton_method; end
        def Other.external_method; end
        alias store save
        attr_accessor :status, dynamic_name
        attr_writer :write_only
        send(:define_method, :refresh) { runtime_change }
        send(:alias_method, :record, :save)
      end
    RUBY
    named = effects.filter_map(&:name)

    assert_equal %i[ external_method record refresh save singleton_method status store ], named.sort
    assert_equal "Other", effects.find { it.name == :external_method }.receiver.source
    assert effects.any? { it.name.nil? }
  end

  test "effects parses a literal Ruby string and leaves invalid source opaque" do
    assert_equal [ :publish ], effects_of("Target.class_eval(code)", source: "def publish; end").map(&:name)
    assert_nil effects_of("Target.class_eval(code)").first.name
    assert_nil effects_of("Target.class_eval(code)", source: "def publish").first.name
  end

  test "effects distinguishes inspection, deferred code and unknown evaluation code" do
    source = <<~RUBY
      Target.instance_eval do
        binding
        private_instance_methods
        proc { define_method(:deferred) {} }
      end
    RUBY

    assert_empty effects_of(source)
    assert_empty effects_of("Target.class_eval {}")
    assert_nil effects_of("Target.class_eval { install_methods }").first.name
    assert_nil effects_of("Target.class_eval { eval(dynamic_source) }").first.name
    assert_nil effects_of("Target.class_eval { class Unindexed; end }").first.name
  end

  test "effects keeps evaluated removals distinct from installed methods" do
    named, dynamic = effects_of("Target.class_eval { undef_method(:new, method_name) }")

    assert_equal [ :removal, :removal ], [ named.kind, dynamic.kind ]
    assert_equal :new, named.name
    assert_nil dynamic.name
  end

  test "effects keeps an invoked callable or delegated evaluation opaque" do
    assert_nil effects_of("Target.class_eval { (-> { define_method(:hidden) {} }).call }").first.name
    delegated = effects_of("Target.class_eval { Other.module_eval(code) }").first

    assert_equal "Other", delegated.receiver.source
    assert_nil delegated.name
  end

  test "effects keeps an interpolated alias name opaque" do
    source = <<~'RUBY'
      Target.class_eval { alias :"#{other}" :save }
    RUBY

    assert_nil effects_of(source).first.name
  end

  test "unqualified_change_to? matches opaque mutations and ignores visibility changes and other receivers" do
    effects = effects_of(<<~RUBY)
      Target.class_eval do
        def find; end
        def Other.save; end
        private :save
        alias_method @selector, :find
      end
    RUBY
    changes = effects.select { it.unqualified_change_to?([ :save ]) }

    assert_equal [ nil ], changes.map(&:name)
  end

  private
    def effects_of(code, source: nil)
      node = Helpers.call_of(processed_source(code).ast)

      RuboCop::Callbacksystems::Methods::EvaluatedDefinitions.new(node, source:).effects
    end
end

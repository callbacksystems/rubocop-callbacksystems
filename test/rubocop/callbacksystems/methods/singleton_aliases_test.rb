require "test_helper"

class RuboCop::Callbacksystems::Methods::SingletonAliasesTest < HelpersTestCase
  test "direct finds literal aliases installed in the singleton method table" do
    reader = aliases_in <<~RUBY
      module Pricing
        class << self
          alias publish module_function
          alias_method :export, :publish if enabled?
          alias_method name, :module_function
          Other.alias_method :elsewhere, :publish
        end

        singleton_class.send(:alias_method, :expose, :publish)
        alias quote value
      end
    RUBY

    assert_equal [ %i[ publish module_function ], %i[ expose publish ] ], reader.direct.map { [ it.name, it.original ] }
  end

  test "names_for follows aliases and possible aliases available before a call" do
    source = processed_source <<~RUBY
      module Pricing
        class << self
          alias publish module_function
          alias_method :export, :publish if enabled?
          Other.class_eval { alias_method :elsewhere, :publish }
        end

        singleton_class.alias_method :expose, :export
        self.expose
        singleton_class.alias_method :later, :expose
        singleton_class.alias_method :ignore, :other
      end
    RUBY
    reader = RuboCop::Callbacksystems::Methods::SingletonAliases.new(source.ast)
    call = source.ast.each_descendant(:send).find { it.method?(:expose) }

    assert_equal Set[:module_function, :publish, :export, :expose], reader.names_for(:module_function, before: call)
  end

  private
    def aliases_in(source)
      RuboCop::Callbacksystems::Methods::SingletonAliases.new(processed_source(source).ast)
    end
end

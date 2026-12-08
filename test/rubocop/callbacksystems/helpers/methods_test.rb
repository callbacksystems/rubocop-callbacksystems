require "test_helper"

class RuboCop::Callbacksystems::Helpers::MethodsTest < HelpersTestCase
  test "self_receiver? recognizes only the implicit or explicit self receiver" do
    assert Helpers.self_receiver?(nil)
    assert Helpers.self_receiver?(processed_source("self").ast)
    assert_not Helpers.self_receiver?(processed_source("other").ast)
  end

  test "builder_method? tells a call that builds or finds a record from any other call" do
    sources = [ "User.new(name: 1)", "User.find_by(name: 1)", "user.save" ]
    creation, lookup, other = sources.map { processed_source(it).ast }

    assert Helpers.builder_method?(creation)
    assert Helpers.builder_method?(lookup)
    assert_not Helpers.builder_method?(other)
  end

  test "parameter_names_of returns names of positional and keyword arguments" do
    method = method_named("def foo(a, b = 1, c:, d: 2); end", :foo)

    assert_equal %w[ a b c d ], Helpers.parameter_names_of(method)
  end

  test "parameter_names_of ignores splat, double splat, and block arguments" do
    method = method_named("def foo(a, *rest, **opts, &block); end", :foo)

    assert_equal %w[ a ], Helpers.parameter_names_of(method)
  end

  test "parameter_nodes_of lists the parameters a method declares" do
    method = processed_source("def total(count, rate = 1, *rest, unit:, scope: nil, **options, &block); end").ast

    assert_equal %i[ arg optarg kwarg kwoptarg ], Helpers.parameter_nodes_of(method).map(&:type)
  end

  test "parameter_node? returns true for parameter node types and false otherwise" do
    method = method_named("def foo(a, *rest); end", :foo)
    positional, splat = method.arguments.children

    assert Helpers.parameter_node?(positional)
    assert_not Helpers.parameter_node?(splat)
    assert_not Helpers.parameter_node?(nil)
  end

  test "inside_initialize? returns true for nodes inside def initialize" do
    ast = processed_source(<<~RUBY).ast
      class Foo
        def initialize
          @x = compute
        end
      end
    RUBY
    ivasgn = ast.each_node(:ivasgn).first

    assert Helpers.inside_initialize?(ivasgn)
  end

  test "inside_initialize? returns true for nodes inside def self.initialize" do
    ast = processed_source(<<~RUBY).ast
      class Foo
        def self.initialize
          @x = compute
        end
      end
    RUBY
    ivasgn = ast.each_node(:ivasgn).first

    assert Helpers.inside_initialize?(ivasgn)
  end

  test "inside_initialize? returns false for nodes outside initialize" do
    ast = processed_source(<<~RUBY).ast
      class Foo
        def setup
          @x = compute
        end
      end
    RUBY
    ivasgn = ast.each_node(:ivasgn).first

    assert_not Helpers.inside_initialize?(ivasgn)
  end

  test "direct_instance_method? recognizes an instance method on a named class" do
    root = processed_source("class Order; def ship; end; def self.ship; end; end").ast
    instance, singleton = root.each_node(:def, :defs).to_a

    assert Helpers.direct_instance_method?(instance)
    assert_not Helpers.direct_instance_method?(singleton)
  end

  test "direct_method_definition? distinguishes named-owner methods from definitions below runtime boundaries" do
    methods = processed_source(<<~RUBY).ast.each_node(:def).to_a
      class Report
        def direct; end

        Wrapper = Class.new do
          def wrapped; end
        end

        def outer
          def nested; end
        end
      end
    RUBY

    assert Helpers.direct_method_definition?(methods.first)
    assert_not Helpers.direct_method_definition?(methods.second)
    assert_not Helpers.direct_method_definition?(methods.last)
  end

  test "class_method_definition? recognizes methods of the enclosing class on both singleton forms" do
    root = processed_source(<<~RUBY).ast
      class Order
        def self.ship; end
        def receiver.ship; end

        class << self
          def build; end
        end
      end
    RUBY
    on_class, on_other, singleton_section = root.each_node(:def, :defs).to_a

    assert Helpers.class_method_definition?(on_class)
    assert_not Helpers.class_method_definition?(on_other)
    assert Helpers.class_method_definition?(singleton_section)
  end

  test "class_method_section? recognizes a self singleton and a Rails concern class methods block" do
    source = processed_source <<~RUBY
      module Printable
        extend ActiveSupport::Concern
        class_methods { def print_all; end }
      end
    RUBY
    concern_block = source.ast.each_node(:block).first

    assert Helpers.class_method_section?(processed_source("class << self; end").ast)
    assert Helpers.class_method_section?(concern_block)
    assert_not Helpers.class_method_section?(processed_source("class << printer; end").ast)
  end

  test "module_function_definitions_in reads copies only while the mode is active" do
    root = processed_source(<<~RUBY).ast
      module Pricing
        def earlier; end
        module_function :earlier
        module_function
        def rate; end
        public
        def discount; end
        self.module_function
        def fee; end
      end
    RUBY

    assert_equal %i[ rate fee ], Helpers.module_function_definitions_in(root).map(&:method_name)
    assert_empty Helpers.module_function_definitions_in(processed_source("class Order; end").ast)
  end

  test "module_function_definitions_in tracks possible activation without entering deferred or rebound bodies" do
    root = processed_source(<<~RUBY).ast
      module Pricing
        activate = -> { module_function }
        Other.class_eval { module_function }
        def discount; end

        module_function if export?
        def rate; end

        public
        def fee; end
      end
    RUBY

    assert_equal [ :rate ], Helpers.module_function_definitions_in(root).map(&:method_name)
  end

  test "instance_method_definitions_in reads direct definitions and visibility wrappers" do
    root = processed_source(<<~RUBY).ast
      class Order
        def ship; end
        private def invoice; end
        private :examples
        def self.create; end
      end
    RUBY
    definitions = root.body.children.map do |statement|
      Helpers.instance_method_definitions_in(statement).map(&:method_name)
    end

    assert_equal [ [ :ship ], [ :invoice ], [], [] ], definitions
  end

  test "method_definitions_of reads wrapped class methods and explicit receivers" do
    root = processed_source(<<~RUBY).ast
      class Order
        def self.ship; end
        private_class_method def self.invoice; end
        builder.private def unrelated; end
      end
    RUBY
    definitions = root.body.children.map do |statement|
      Helpers.method_definitions_of(statement).map(&:method_name)
    end

    assert_equal [ [ :ship ], [ :invoice ], [] ], definitions
  end

  test "module_function_declaration? recognizes both literal forms on self" do
    assert Helpers.module_function_declaration?(processed_source("module_function").ast)
    assert Helpers.module_function_declaration?(processed_source("self.module_function :price").ast)
    assert_not Helpers.module_function_declaration?(processed_source("Other.module_function :price").ast)
  end

  test "module_function_declaration? reads literal reflective macro calls" do
    assert Helpers.module_function_declaration?(processed_source("send(:module_function)").ast)
    assert Helpers.module_function_declaration?(processed_source('self.__send__("module_function", :price)').ast)
    assert_not Helpers.module_function_declaration?(processed_source("Other.send(:module_function)").ast)
  end

  test "module_function_declaration? recognizes a named copy through a singleton alias" do
    source = processed_source <<~RUBY
      module Pricing
        def rate = :instance
        singleton_class.alias_method :publish, :module_function
        self.publish :rate
      end
    RUBY

    assert Helpers.module_function_declaration?(source.ast.body.children.last)
    assert_empty Helpers.module_function_definitions_in(source.ast)
  end

  test "method_alias_arguments_of reads keyword aliases and reflective calls on self" do
    keyword = processed_source("alias old_name new_name").ast
    reflective = processed_source("method(:alias_method).call(:old_name, :new_name)").ast
    unrelated = processed_source("other.alias_method(:old_name, :new_name)").ast

    assert_equal %i[ old_name new_name ], Helpers.method_alias_arguments_of(keyword).map(&:value)
    assert_equal %i[ old_name new_name ], Helpers.method_alias_arguments_of(reflective).map(&:value)
    assert_nil Helpers.method_alias_arguments_of(unrelated)
  end

  test "literal_method_name_of recognizes literal strings and symbols" do
    assert_equal :check, Helpers.literal_method_name_of(processed_source(":check").ast)
    assert_equal :check, Helpers.literal_method_name_of(processed_source('"check"').ast)
    assert_nil Helpers.literal_method_name_of(processed_source("method_name").ast)
  end

  test "single_send_private_non_predicate? returns true for a private method whose body is a single send" do
    method = method_named(<<~RUBY, :baz)
      class Bar
        private
          def baz
            other
          end
      end
    RUBY

    assert Helpers.single_send_private_non_predicate?(method)
  end

  test "single_send_private_non_predicate? returns false for a method with an empty body" do
    method = method_named(<<~RUBY, :baz)
      class Bar
        private
          def baz
          end
      end
    RUBY

    assert_not Helpers.single_send_private_non_predicate?(method)
  end

  test "single_send_private_non_predicate? returns false for a public method" do
    method = method_named(<<~RUBY, :baz)
      class Bar
        def baz
          other
        end
      end
    RUBY

    assert_not Helpers.single_send_private_non_predicate?(method)
  end

  test "single_send_private_non_predicate? returns false for a protected method" do
    processed = processed_source <<~RUBY
      class Foo
        protected
          def bar
            baz
          end
      end
    RUBY
    method = processed.ast.each_node(:def).first

    assert_not Helpers.single_send_private_non_predicate?(method)
  end

  test "single_send_private_non_predicate? returns false for a private predicate method" do
    method = method_named(<<~RUBY, :baz?)
      class Bar
        private
          def baz?
            other
          end
      end
    RUBY

    assert_not Helpers.single_send_private_non_predicate?(method)
  end
end

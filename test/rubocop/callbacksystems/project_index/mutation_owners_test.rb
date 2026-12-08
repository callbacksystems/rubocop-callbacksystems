require "test_helper"

class RuboCop::Callbacksystems::ProjectIndex::MutationOwnersTest < HelpersTestCase
  include TemporaryProject

  test "declared_name_for distinguishes declared namespaces from inferred placeholders" do
    path = create_file("lib/example.rb", <<~RUBY)
      class Parent; end
      Alias = Parent
      Computed = Parent.itself
      class << Computed; end
      Alias.class_eval {}
      Computed.class_eval {}
    RUBY
    owners = owners_at(path)
    declared, computed = eval_calls_at(path).map(&:receiver)

    assert_equal "Parent", owners.declared_name_for(declared)
    assert_nil owners.declared_name_for(computed)
  end

  test "callers_of finds the concrete namespaces that invoke a receiver-dependent installer" do
    path = create_file("lib/example.rb", <<~RUBY)
      class Module
        def configure(input)
        end
      end

      class Invoice
        configure(code)
      end
      class Receipt; end
      Receipt.configure(code)

      class Unrelated
        def self.configure(input)
        end
      end
      Unrelated.configure(code)
    RUBY
    owners = owners_at(path)
    method = RuboCop::AST::ProcessedSource.from_file(path, RUBY_VERSION.to_f).ast.each_node(:def).first

    assert_equal %w[ Invoice Receipt ], owners.callers_of(method).compact.sort
    assert_equal [ nil ], owners.callers_of(processed_source("def unused; end").ast)
  end

  test "callers_of leaves an unresolved call without a proven receiver" do
    path = create_file("lib/example.rb", <<~RUBY)
      module Installer
        def configure(input)
        end
      end

      class Unrelated; end
      Unrelated.configure(source)
    RUBY
    owners = owners_at(path)
    method = RuboCop::AST::ProcessedSource.from_file(path, RUBY_VERSION.to_f).ast.each_node(:def).first

    assert_equal [ nil ], owners.callers_of(method)
  end

  test "callers_of ignores a native method with the same name" do
    path = create_file("lib/example.rb", <<~RUBY)
      module Installer
        def open(input)
        end
      end

      File.open(path)
    RUBY
    owners = owners_at(path)
    method = RuboCop::AST::ProcessedSource.from_file(path, RUBY_VERSION.to_f).ast.each_node(:def).first

    assert_equal [ nil ], owners.callers_of(method)
  end

  test "indexes_mixins? checks indexed relationships when a graph is available" do
    path = create_file("lib/example.rb", "module Hook; end; class Owner; prepend Hook; end")
    ast = RuboCop::AST::ProcessedSource.from_file(path, RUBY_VERSION.to_f).ast
    arguments = ast.each_node(:send).find { it.method?(:prepend) }.arguments

    assert owners_at(path).indexes_mixins?(arguments)
    assert_not RuboCop::Callbacksystems::ProjectIndex::MutationOwners.new(nil).indexes_mixins?(arguments)
  end

  test "indexes_superclass? checks the indexed location only when a graph is available" do
    path = create_file("lib/example.rb", "class Example < Object; end")
    parent = RuboCop::AST::ProcessedSource.from_file(path, RUBY_VERSION.to_f).ast.parent_class
    location = RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(parent.source_range)

    assert owners_at(path).indexes_superclass?(location)
    assert_not RuboCop::Callbacksystems::ProjectIndex::MutationOwners.new(nil).indexes_superclass?(location)
  end

  test "names_for resolves constants, singleton classes, local aliases and literal iterations" do
    names = receiver_names_of <<~RUBY
      class First; end
      class Second; end
      alias_of_first = First

      alias_of_first.class_eval {}
      Second.singleton_class.class_eval {}
      [First, Second].each { |receiver| receiver.class_eval {} }
      other.singleton_class(unknown).class_eval {}
      Missing.class_eval {}
    RUBY

    assert_equal [ [ "First" ], [ "Second" ], %w[ First Second ], [ nil ], [ nil ] ], names
  end

  test "names_for resolves directly invoked local lambda arguments and retains escaped ones" do
    names = receiver_names_of <<~RUBY
      class First; end
      class Second; end
      setup = ->(receiver) { receiver.class_eval {} }
      setup.call(First)
      setup.(Second)
      unavailable = lambda { |receiver| receiver.class_eval {} }
      registry.store(unavailable)
      from_elsewhere.class_eval {}
      records.each { |record| record.class_eval {} }
    RUBY

    assert_equal [ %w[ First Second ], [ nil ], [ nil ], [ nil ] ], names
  end

  test "names_for follows constant aliases to their namespace and retains non-namespace values as unknown" do
    names = receiver_names_of <<~RUBY
      class First; end
      FirstAlias = First
      SecondAlias = FirstAlias
      Other = 1

      SecondAlias.class_eval {}
      Other.class_eval {}
    RUBY

    assert_equal [ [ "First" ], [ nil ] ], names
  end

  test "names_for leaves ordinary parameters and unassigned lambdas unknown" do
    assert_equal [ [ nil ] ], receiver_names_of("def configure(target); target.class_eval { }; end")
    assert_equal [ [ nil ] ], receiver_names_of("->(target) { target.class_eval { } }")
    assert_equal [ [ nil ] ], receiver_names_of("each { |target| target.class_eval { } }")
  end

  private
    def receiver_names_of(source)
      path = create_file("lib/example.rb", source)
      owners = owners_at(path)

      eval_calls_at(path).map { owners.names_for(it.receiver) }
    end

    def owners_at(path)
      flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?

      index = RuboCop::ProjectIndexLoader.build_index([ path ])
      RuboCop::Callbacksystems::ProjectIndex::MutationOwners.new(index)
    end

    def eval_calls_at(path)
      RuboCop::AST::ProcessedSource.from_file(path, RUBY_VERSION.to_f).ast.each_node(:send)
        .select { it.method?(:class_eval) }
    end
end

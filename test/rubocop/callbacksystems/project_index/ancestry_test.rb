require "test_helper"

class RuboCop::Callbacksystems::ProjectIndex::AncestryTest < ActiveSupport::TestCase
  include TemporaryProject

  test "resolved? passes qualified unresolved superclass and mixin names to the caller" do
    path = create_file("app/models/invoice.rb", <<~RUBY)
      module Metadata
        extend ActiveSupport::Concern
      end

      class Invoice < ::ActiveRecord::Base
        include Metadata
      end
    RUBY
    flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?
    index = RuboCop::ProjectIndexLoader.build_index([ path ])
    ancestry = RuboCop::Callbacksystems::ProjectIndex::Ancestry.new(index)
    resolved = %w[ ActiveRecord::Base ActiveSupport::Concern ]

    assert ancestry.resolved?(index["Invoice"].ancestors) { resolved.include?(it) }
    assert_not ancestry.resolved?(index["Invoice"].ancestors) { it == "ActiveRecord::Base" }
    assert_not ancestry.resolved?(index["Invoice"].ancestors)
  end

  test "resolved? reads namespace links through visibility declarations" do
    path = create_file("lib/archive.rb", <<~RUBY)
      module Archive
        class Entry
        end

        private_constant :Entry
      end
    RUBY
    flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?
    index = RuboCop::ProjectIndexLoader.build_index([ path ])
    ancestry = RuboCop::Callbacksystems::ProjectIndex::Ancestry.new(index)

    assert ancestry.resolved?(index["Archive::Entry"].ancestors)
  end

  test "resolved? leaves an unresolved link from a synthetic document unnamed" do
    flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?
    index = Rubydex::Graph.new
    index.index_source("rubydex:virtual", "class Archive < Unknown; end", "ruby")
    index.resolve
    ancestry = RuboCop::Callbacksystems::ProjectIndex::Ancestry.new(index)

    assert_not ancestry.resolved?(index["Archive"].ancestors) { it == "Unknown" }
  end

  test "indexes_mixins? distinguishes recorded mixin arguments from unindexed attachments" do
    path = create_file("lib/owner.rb", <<~RUBY)
      module Mixin; end
      class Owner
        include Mixin
      end
      lookup_owner.include(Mixin)
    RUBY
    flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?
    index = RuboCop::ProjectIndexLoader.build_index([ path ])
    ancestry = RuboCop::Callbacksystems::ProjectIndex::Ancestry.new(index)
    ast = RuboCop::AST::ProcessedSource.new(File.read(path), RUBY_VERSION.to_f, path).ast
    first, second = ast.each_node(:send).select { it.method?(:include) }

    assert ancestry.indexes_mixins?(first.arguments)
    assert_not ancestry.indexes_mixins?(second.arguments)
  end

  test "indexes_superclass? distinguishes superclass links from reflective constant reads" do
    source = "class Base; end; class Known < Base; end; class Reflective < Object.const_get(:Base); end"
    path = create_file("lib/inheritance.rb", source)
    flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?
    index = RuboCop::ProjectIndexLoader.build_index([ path ])
    ancestry = RuboCop::Callbacksystems::ProjectIndex::Ancestry.new(index)
    _, known, reflective = RuboCop::AST::ProcessedSource.new(source, RUBY_VERSION.to_f, path).ast.children

    assert ancestry.indexes_superclass?(RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(known.parent_class.source_range))
    assert_not ancestry.indexes_superclass?(RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(reflective.parent_class.source_range))
  end

  test "singleton_opened_at reads a singleton declaration's source range" do
    source = "class Owner; class << self; def build = new; end; end"
    path = create_file("lib/owner.rb", source)
    flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?
    index = RuboCop::ProjectIndexLoader.build_index([ path ])
    ancestry = RuboCop::Callbacksystems::ProjectIndex::Ancestry.new(index)
    ast = RuboCop::AST::ProcessedSource.new(source, RUBY_VERSION.to_f, path).ast

    assert_equal "Owner", ancestry.singleton_opened_at(RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(ast.body.source_range)).attached_class.name
    assert_nil ancestry.singleton_opened_at(RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(ast.source_range))
  end
end

require "test_helper"

class RuboCop::Callbacksystems::ProjectIndex::SourceViewTest < ActiveSupport::TestCase
  include TemporaryProject

  test "for isolates the buffer and caches its view within one index generation" do
    path = create_file "order.rb", "class OldOrder; end\n"
    dependency = create_file "line.rb", "class OldLine; end\n"
    index = RuboCop::ProjectIndexLoader.build_index([ path, dependency ])
    source = RuboCop::ProcessedSource.new("class Order; end\n", RUBY_VERSION.to_f, path)
    reader = RuboCop::Callbacksystems::ProjectIndex::SourceView
    view = reader.for(index, source:)

    assert_same view, reader.for(index, source:)
    assert_equal %w[ Order OldLine ], [ view["Order"].name, view["OldLine"].name ]
    assert_nil view["OldOrder"]
    assert_predicate index["OldOrder"], :itself
    assert_nil index["Order"]
  end

  test "for rebuilds the view after an accepted revision to another file" do
    path = create_file "order.rb", "class OldOrder; end\n"
    dependency = create_file "line.rb", "class OldLine; end\n"
    index = RuboCop::ProjectIndexLoader.build_index([ path, dependency ])
    source = RuboCop::ProcessedSource.new("class Order; end\n", RUBY_VERSION.to_f, path)
    reader = RuboCop::Callbacksystems::ProjectIndex::SourceView
    view = reader.for(index, source:)

    disk = RuboCop::ProcessedSource.from_file(dependency, RUBY_VERSION.to_f)
    RuboCop::Callbacksystems::ProjectIndex::Freshness.update(index, disk, "class Line; end\n")
    updated = reader.for(index, source:)

    assert_not_same view, updated
    assert_predicate updated["Line"], :itself
    assert_nil updated["OldLine"]
    assert_equal "class Line; end", RuboCop::Callbacksystems::Source::FileAst.ast(
      dependency, ruby_version: RUBY_VERSION.to_f, project_index: updated
    ).source
  end

  test "graph declines an invalid buffer" do
    path = create_file "order.rb", "class Order; end\n"
    index = RuboCop::ProjectIndexLoader.build_index([ path ])
    source = RuboCop::ProcessedSource.new("class", RUBY_VERSION.to_f, path)

    assert_nil RuboCop::Callbacksystems::ProjectIndex::SourceView.new(index, source:).graph
  end

  test "graph declines a view when a dependency disappears" do
    path = create_file "order.rb", "class Order; end\n"
    dependency = create_file "line.rb", "class Line; end\n"
    index = RuboCop::ProjectIndexLoader.build_index([ path, dependency ])
    source = RuboCop::ProcessedSource.new("class Order; class Line; end; end\n", RUBY_VERSION.to_f, path)
    File.delete(dependency)

    assert_nil RuboCop::Callbacksystems::ProjectIndex::SourceView.new(index, source:).graph
  end

  test "graph indexes a legacy buffer and retains its original bytes for Ruby readers" do
    path = create_file "order.rb", "class OldOrder; end\n"
    index = RuboCop::ProjectIndexLoader.build_index([ path ])
    buffer = "# encoding: ISO-8859-1\nclass Caf\xE9; end\n".b
    source = RuboCop::ProcessedSource.new(buffer, RUBY_VERSION.to_f, path)
    graph = RuboCop::Callbacksystems::ProjectIndex::SourceView.new(index, source:).graph

    assert_predicate graph["Café"], :itself
    assert_equal buffer.b, RuboCop::Callbacksystems::ProjectIndex::Freshness.source_for(graph, path)
    assert_equal "Café", RuboCop::Callbacksystems::Source::FileAst.ast(
      path, ruby_version: RUBY_VERSION.to_f, project_index: graph
    ).identifier.const_name
  end

  test "graph declines a valid binary buffer that cannot be represented in UTF-8" do
    path = create_file "order.rb", "class OldOrder; end\n"
    index = RuboCop::ProjectIndexLoader.build_index([ path ])
    buffer = "# encoding: ASCII-8BIT\nVALUE = \"\xFF\"\n".b
    source = RuboCop::ProcessedSource.new(buffer, RUBY_VERSION.to_f, path)

    assert_predicate source, :valid_syntax?
    assert_nil RuboCop::Callbacksystems::ProjectIndex::SourceView.new(index, source:).graph
    assert_predicate index["OldOrder"], :itself
  end

  test "graph retains external Ruby documents that bulk indexing skips" do
    path = create_file "order.rb", "class OldOrder; end\n"
    gemfile = create_file "Gemfile", "class GemfileDeclaration; end\n"
    legacy = create_file "legacy.rb", "# encoding: ISO-8859-1\nclass Legacy; NAME = \"caf\xE9\"; end\n".b
    index = RuboCop::ProjectIndexLoader.build_index([ path, gemfile, legacy ])
    source = RuboCop::ProcessedSource.new("class Order; end\n", RUBY_VERSION.to_f, path)
    graph = RuboCop::Callbacksystems::ProjectIndex::SourceView.new(index, source:).graph

    %w[ Order GemfileDeclaration Legacy ].each { assert_predicate graph[it], :itself }

    assert RuboCop::Callbacksystems::ProjectIndex::Coverage.complete?(graph)
    assert RuboCop::Callbacksystems::ProjectIndex::Coverage.complete?(index)
  end

  test "graph retains declarations without treating an omitted binary source as covered" do
    path = create_file "order.rb", "class OldOrder; end"
    model = create_file "line.rb", "class Line; end"
    binary = create_file "binary.rb", "# encoding: ASCII-8BIT\n# \xFF\nclass Omitted; end\n".b
    index = RuboCop::ProjectIndexLoader.build_index([ path, model, binary ])
    source = RuboCop::ProcessedSource.new("class Order; end", RUBY_VERSION.to_f, path)
    view = RuboCop::Callbacksystems::ProjectIndex::SourceView.for(index, source:)

    assert_predicate RuboCop::ProcessedSource.from_file(binary, RUBY_VERSION.to_f), :valid_syntax?
    assert_equal %w[ Order Line ], [ view["Order"].name, view["Line"].name ]
    assert_nil view["Omitted"]
    assert_not RuboCop::Callbacksystems::ProjectIndex::Coverage.complete?(view)
    assert_not RuboCop::Callbacksystems::ProjectIndex::Coverage.complete?(index)
  end

  test "graph declines a view when the index cannot supply its documents" do
    source = RuboCop::ProcessedSource.new("class Order; end\n", RUBY_VERSION.to_f, project.path_of("order.rb"))

    assert_nil RuboCop::Callbacksystems::ProjectIndex::SourceView.new(UnavailableIndex.new, source:).graph
  end

  private
    class UnavailableIndex
      def documents
        raise Rubydex::Error, "index is unavailable"
      end
    end
end

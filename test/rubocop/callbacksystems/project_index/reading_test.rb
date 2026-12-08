require "test_helper"

class RuboCop::Callbacksystems::ProjectIndex::ReadingTest < ActiveSupport::TestCase
  include TemporaryProject

  test "checksum reads percent-encoded paths and their contents" do
    path = create_file("lib/café space.rb", "class One; end\n")
    timestamp = Time.utc(2020, 1, 1)
    File.utime(timestamp, timestamp, path)
    original = checksum_for(path)

    File.write(path, "class Two; end\n")
    File.utime(timestamp, timestamp, path)

    assert_equal 15, File.size(path)
    assert_equal timestamp, File.mtime(path)
    assert_not_equal original, checksum_for(path)
  end

  test "checksum tolerates a document disappearing after indexing" do
    path = create_file("lib/example.rb", "class Example; end\n")
    index = project_index_for(path)
    FileUtils.rm(path)

    assert_not_empty checksum_for(index)
  end

  test "checksum changes when an omitted Ruby file makes the project incomplete" do
    path = create_file("lib/example.rb", "class Example; end")
    complete = project_index_for(path)
    binary = create_file "lib/binary.rb", "# encoding: ASCII-8BIT\n# \xFF\nclass Omitted; end\n".b
    incomplete = RuboCop::ProjectIndexLoader.build_index([ path, binary ])
    documents = RuboCop::Callbacksystems::ProjectIndex::SourceFile

    assert_equal documents.indexed_in(complete), documents.indexed_in(incomplete)
    assert_not_equal checksum_for(complete), checksum_for(incomplete)
  end

  test "complete? rejects a file with a parse error" do
    path = create_file("lib/broken.rb", "class Broken\n")
    reading = RuboCop::Callbacksystems::ProjectIndex::Reading.for(project_index_for(path))

    assert_not reading.complete?
    assert_not reading.complete?
  end

  test "complete? accepts a parsed file containing reflection" do
    path = create_file("lib/example.rb", "Object.const_get(selector)\n")

    assert RuboCop::Callbacksystems::ProjectIndex::Reading.for(project_index_for(path)).complete?
  end

  private
    def checksum_for(path_or_index)
      index = path_or_index.is_a?(String) ? project_index_for(path_or_index) : path_or_index

      RuboCop::Callbacksystems::ProjectIndex::Reading.for(index).checksum
    end

    def project_index_for(path)
      flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?

      RuboCop::ProjectIndexLoader.build_index([ path ]) || flunk("Expected Rubydex to build the project index")
    end
end

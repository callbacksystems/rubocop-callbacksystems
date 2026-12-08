require "test_helper"

class RuboCop::Callbacksystems::ProjectIndex::LibrarySourcesTest < ActiveSupport::TestCase
  include TemporaryProject

  test "required_paths follows default gem requires and keeps bundled versions authoritative" do
    gem_source = create_file("gems/sample/lib/source.rb", <<~RUBY)
      require "forwardable"
      require("delegate")
      require "rubygems"
      require "fileutils"
      require "timeout"
    RUBY
    bundled = create_file("gems/fileutils/lib/fileutils.rb", "# Bundled FileUtils")
    forwardable = create_file("ruby/forwardable.rb", 'require "delegate"')
    delegate = create_file("ruby/delegate.rb", 'require "forwardable"')
    create_file("ruby/fileutils.rb", "# Default FileUtils")
    create_file("ruby/rubygems.rb", "# RubyGems boot file")
    sources = RuboCop::Callbacksystems::ProjectIndex::LibrarySources.new \
      [ gem_source, bundled ], library: project.path_of("ruby")

    assert_equal [ delegate, forwardable ].sort, sources.required_paths.sort
  end

  test "required_paths tolerates a source file that disappeared after discovery" do
    path = project.path_of("gems/removed/lib/source.rb")
    sources = RuboCop::Callbacksystems::ProjectIndex::LibrarySources.new([ path ], library: project.path_of("ruby"))

    assert_empty sources.required_paths
  end
end

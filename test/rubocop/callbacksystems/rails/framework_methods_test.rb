require "test_helper"

class RuboCop::Callbacksystems::Rails::FrameworkMethodsTest < ActiveSupport::TestCase
  include TemporaryProject

  test "installed reuses the metadata reader for the installed framework" do
    assert_same RuboCop::Callbacksystems::Rails::FrameworkMethods.installed, RuboCop::Callbacksystems::Rails::FrameworkMethods.installed
  end

  test "installed returns nothing in a bundle without Active Record" do
    specification = Gem.loaded_specs.delete("activerecord")

    assert_nil Class.new(RuboCop::Callbacksystems::Rails::FrameworkMethods).installed
  ensure
    Gem.loaded_specs["activerecord"] = specification
  end

  test "source_path? only recognizes sources within loaded Rails gems" do
    framework = RuboCop::Callbacksystems::Rails::FrameworkMethods
    specification = Gem.loaded_specs.fetch("activerecord")
    file = File.join(specification.full_gem_path, "lib/active_record/base.rb")

    assert framework.source_path?(file)
    assert_not framework.source_path?("#{specification.full_gem_path}-custom/patch.rb")

    Gem.loaded_specs.delete("activerecord")

    assert_not framework.source_path?(file)
  ensure
    Gem.loaded_specs["activerecord"] = specification
  end

  test "available? reads Active Record with no application or database" do
    assert_predicate RuboCop::Callbacksystems::Rails::FrameworkMethods.installed, :available?
  end

  test "available? declines when the Ruby process cannot load the framework" do
    gemfile = ENV.fetch("BUNDLE_GEMFILE", nil)
    ENV["BUNDLE_GEMFILE"] = project.path_of("missing_gemfile")

    assert_not_predicate RuboCop::Callbacksystems::Rails::FrameworkMethods.new, :available?
  ensure
    ENV["BUNDLE_GEMFILE"] = gemfile
  end

  test "possibly_defines? distinguishes inherited class and instance methods" do
    framework = RuboCop::Callbacksystems::Rails::FrameworkMethods.installed

    assert framework.possibly_defines?("ActiveRecord::Base", :save, singleton: false)
    assert framework.possibly_defines?("ActiveRecord::Base", :create, singleton: true)
    assert_not framework.possibly_defines?("ActiveRecord::Base", :save, singleton: true)
  end

  test "attribute_method_names_for uses the version's registered prefixes and suffixes" do
    names = RuboCop::Callbacksystems::Rails::FrameworkMethods.installed.attribute_method_names_for("priority")

    assert_includes names, "priority"
    assert_includes names, "saved_change_to_priority"
  end

  test "source? recognizes the installed Rails sources by filesystem location" do
    flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?

    framework = RuboCop::Callbacksystems::Rails::FrameworkMethods.installed
    file = File.join(Gem.loaded_specs.fetch("activerecord").full_gem_path, "lib/active_record/base.rb")
    source = RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(file)
    location = Rubydex::Location.new(uri: source.uri, start_line: 0, start_column: 0, end_line: 0, end_column: 0)

    assert framework.source?(location)
    assert_not framework.source?(Struct.new(:uri).new("rubydex:built-in"))
  end
end

require "test_helper"

class RuboCop::Callbacksystems::Rails::BootSourcesTest < ActiveSupport::TestCase
  include TemporaryProject

  test "paths follows transitive requires from Rails configuration without revisiting a file" do
    application = create_file "config/application.rb", 'require_relative "boot"'
    boot = create_file "config/boot.rb", <<~RUBY
      require_relative "application"
      require_relative "../lib/engine"
    RUBY
    engine = create_file "lib/engine.rb", "class Engine < Rails::Engine; end"
    create_file "lib/unrelated.rb", "class Unrelated; end"

    assert_equal [ application, boot, engine ].sort, boot_sources.paths.sort
  end

  test "paths follows unsaved Rails boot requires from the project index" do
    application = create_file "config/application.rb", 'require_relative "disk_settings"'
    saved = create_file "config/disk_settings.rb", "SavedSettings"
    edited = create_file "config/buffer_settings.rb", "BufferSettings"
    index = RuboCop::ProjectIndexLoader.build_index([ application, saved, edited ])
    file = RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(application)
    freshness = RuboCop::Callbacksystems::ProjectIndex::Freshness
    freshness.register_source_view(index, revisions: { file => 'require_relative "buffer_settings"' })

    assert_equal [ application, edited ].sort, boot_sources(project_index: index).paths.sort
  end

  test "paths includes configured initializer directories and files" do
    application = create_file "config/application.rb", <<~RUBY
      config.paths["config/initializers"] << "config/extensions"
      config.paths["config/initializers"].concat(["config/initializer.rb"])
      config.paths["config/initializers"] = ["config/other"]
      config.paths["config/initializers"].first
      config.paths.add("config/initializers", with: "config/custom.rb")
      config.paths.add("config/initializers")
      config.paths.values
      def paths = { "cache" => "tmp/cache" }
      paths.fetch("cache")
      ordinary = []
      ordinary << "config/ignored"
      def concat(values) = values
      concat(["config/ignored"])
    RUBY
    extension = create_file "config/extensions/nested/inflections.rb", "Extension"
    initializer = create_file "config/initializer.rb", "Initializer"
    other = create_file "config/other/inflections.rb", "Other"
    custom = create_file "config/custom.rb", "Custom"
    create_file "config/ignored/not_loaded.rb", "Ignored"

    expected = [ application, extension, initializer, other, custom, project.path_of("config/initializers") ]

    assert_equal expected.sort, boot_sources.paths.sort
  end

  test "paths follows local Gemfile entrypoints without evaluating the manifest" do
    application = create_file "config/application.rb", <<~RUBY
      require "bundler/setup"
      Bundler.require(*Rails.groups)
    RUBY
    manifest = create_file "Gemfile", <<~RUBY
      File.write("executed", "yes")
      gem "shop", path: "engines/shop", require: "shop/start"
      gem "tools", path: "engines/tools", require: ["tools.rb"]
      path "engines/audit" do
        gem "audit-engine"
      end
      gem "disabled", path: ENV.fetch("DISABLED_PATH"), require: false
      gem "remote"
    RUBY
    lock = create_file "Gemfile.lock", "BUNDLED WITH\n   4.1.0\n"
    shop = create_file "engines/shop/lib/shop/start.rb", "class ShopEngine < Rails::Engine; end"
    tools = create_file "engines/tools/lib/tools.rb", "class Tools; end"
    create_file "engines/tools/config/initializers/ignored.rb", "Ignored"
    create_file "engines/audit/lib/.keep"
    audit = create_file "engines/audit/source/audit/engine.rb", "class AuditEngine < Rails::Engine; end"
    create_file "engines/disabled/lib/disabled.rb", "class DisabledEngine < Rails::Engine; end"

    assert_equal [ application, manifest, lock, shop, tools, audit ].sort, boot_sources.paths.sort
    assert_not File.exist?(project.path_of("executed"))
    assert_not boot_sources.uncertain?
  end

  test "paths follows a manual bundled require through declared gemspec load paths" do
    create_file "config/application.rb", <<~RUBY
      require_relative "boot"
      require "shop"
    RUBY
    create_file "config/boot.rb", 'require "bundler/setup"'
    create_file "Gemfile", 'gem "shop", path: File.expand_path("engines/shop", __dir__), require: false'
    specification = create_file "engines/shop/shop.gemspec", <<~RUBY
      Gem::Specification.new do |spec|
        File.write("executed", "yes")
        spec.require_paths = ["lib", "runtime"]
      end
    RUBY
    create_file "engines/shop/lib/shop.rb", 'require "shop/engine"'
    engine = create_file "engines/shop/runtime/shop/engine.rb", "class ShopEngine < Rails::Engine; end"
    initializer = create_file "engines/shop/config/initializers/inflections.rb", "Inflections"
    unrelated = create_file "engines/shop/unused/shop/engine.rb", "Unrelated"
    reader = boot_sources

    [ specification, engine, initializer ].each { assert_includes reader.paths, it }

    assert_not_includes reader.paths, unrelated
    assert_not File.exist?(project.path_of("executed"))
    assert_not reader.uncertain?
  end

  test "paths follows Gemfile includes and resolves relative paths inside them" do
    create_file "config/application.rb", "Bundler.require"
    create_file "Gemfile", <<~RUBY
      eval_gemfile "bundle/local"
      eval_gemfile "bundle/local"
    RUBY
    include_file = create_file "bundle/local", 'eval_gemfile "nested/engines"'
    nested_file = create_file "bundle/nested/engines", 'gem "shop", path: "../../engines/shop"'
    engine = create_file "engines/shop/lib/shop.rb", "class ShopEngine < Rails::Engine; end"
    initializer = create_file "engines/shop/config/initializers/inflections.rb", "Inflections"
    reader = boot_sources

    [ include_file, nested_file, engine, initializer ].each { assert_includes reader.paths, it }

    assert_not reader.uncertain?
  end

  test "paths preserves the path source of a Gemfile included inside a path block" do
    create_file "config/application.rb", 'Bundler.setup; require "shop"'
    create_file "Gemfile", <<~RUBY
      path "engines/shop" do
        eval_gemfile "bundle/engines"
      end
    RUBY
    manifest = create_file "bundle/engines", 'gem "shop", require: false'
    engine = create_file "engines/shop/lib/shop.rb", "class ShopEngine < Rails::Engine; end"
    reader = boot_sources

    assert_includes reader.paths, manifest
    assert_includes reader.paths, engine
    assert_not reader.uncertain?
  end

  test "paths follows the selected Bundler manifest and its lockfile" do
    create_file "config/application.rb", 'require_relative "boot"; require "shop"'
    create_file "config/boot.rb", <<~RUBY
      ENV["BUNDLE_GEMFILE"] = File.expand_path("../Gemfile.web", __dir__)
      ENV["BUNDLE_GEMFILE"] ||= File.expand_path("../Gemfile", __dir__)
      require "bundler/setup"
    RUBY
    ignored = create_file "Gemfile", 'gem "other", path: "engines/other"'
    manifest = create_file "Gemfile.web", 'gem "shop", path: "engines/shop", require: false'
    lockfile = create_file "Gemfile.web.lock"
    engine = create_file "engines/shop/lib/shop.rb", "class ShopEngine < Rails::Engine; end"
    reader = boot_sources

    [ manifest, lockfile, engine ].each { assert_includes reader.paths, it }

    assert_not_includes reader.paths, ignored
  end

  test "paths follows Bundler's gems.rb manifest and gems.locked naming" do
    create_file "config/application.rb", <<~RUBY
      ENV["OTHER_MANIFEST"] ||= "Gemfile"
      settings["BUNDLE_GEMFILE"] = "Gemfile"
      ::ENV["BUNDLE_GEMFILE"] ||= "./gems.rb"
      Bundler.setup
    RUBY
    manifest = create_file "gems.rb"
    lockfile = create_file "gems.locked"
    reader = boot_sources

    assert_includes reader.paths, manifest
    assert_includes reader.paths, lockfile
    assert_not reader.uncertain?
  end

  test "paths prefers gems.rb to Gemfile when Bundler has no manifest override" do
    create_file "config/application.rb", 'Bundler.setup; require "shop"'
    fallback = create_file "Gemfile", 'gem "other", path: "engines/other"'
    manifest = create_file "gems.rb", 'gem "shop", path: "engines/shop", require: false'
    lockfile = create_file "gems.locked"
    engine = create_file "engines/shop/lib/shop.rb", "class ShopEngine < Rails::Engine; end"
    reader = boot_sources

    [ manifest, lockfile, engine ].each { assert_includes reader.paths, it }

    assert_not_includes reader.paths, fallback
  end

  test "paths follows configured application environment directories" do
    create_file "config/application.rb", <<~RUBY
      class Main < Rails::Application
        config.paths["config/environments"] = "settings/environments"
        config.paths["config/environments"] << "settings/extra"
      end
    RUBY
    production = create_file "settings/environments/production.rb", "Production"
    extra = create_file "settings/extra/review.rb", "Review"
    ignored = create_file "config/environments/test.rb", "Ignored"
    reader = boot_sources

    assert_includes reader.paths, production
    assert_includes reader.paths, extra
    assert_not_includes reader.paths, ignored
  end

  test "paths follows environment files registered directly as well as directories" do
    create_file "config/application.rb", <<~RUBY
      class Main < Rails::Application
        config.paths["config/environments"] = ["boot/settings.rb", "settings/environments"]
      end
    RUBY
    custom = create_file "boot/settings.rb", 'require_relative "inflections"'
    inflections = create_file "boot/inflections.rb", "CustomInflections"
    production = create_file "settings/environments/production.rb", "Production"
    reader = boot_sources

    [ custom, inflections, production ].each { assert_includes reader.paths, it }
  end

  test "paths resolves initializer paths against the engine or application receiving the configuration" do
    create_file "config/application.rb", <<~RUBY
      Bundler.require

      class Application < Rails::Application
        config.paths["config/initializers"] << "config/extensions"
      end
    RUBY
    create_file "Gemfile", 'gem "shop", path: "engines/shop"'
    create_file "engines/shop/lib/shop.rb", 'require "shop/engine"'
    definition = create_file "engines/shop/lib/shop/engine.rb", <<~RUBY
      class ShopEngine < Rails::Engine
        configuration = config
        configuration.root = File.expand_path("../../isolated", __dir__)
        config.paths["config/initializers"] << "config/extensions"
        Rails.application.config.paths["config/initializers"] << "config/host"
      end
    RUBY
    engine = create_file "engines/shop/isolated/config/extensions/engine.rb", "Engine"
    standard = create_file "engines/shop/isolated/config/initializers/standard.rb", "Standard"
    host = create_file "config/host/host.rb", "Host"
    application = create_file "config/extensions/extension.rb", "Application"
    ignored = create_file "engines/shop/config/initializers/ignored.rb", "Ignored"
    create_file "lib/shop/engine.rb", "OutsideBundle"
    reader = boot_sources

    [ definition, engine, standard, host, application ].each { assert_includes reader.paths, it }

    assert_not_includes reader.paths, ignored
    assert_not reader.uncertain?
  end

  test "paths uses an absolute engine root" do
    create_file "config/application.rb", 'require_relative "../engines/shop/lib/shop"'
    root = project.path_of("engines/shop/isolated")
    initializer = create_file "engines/shop/isolated/config/initializers/inflections.rb", "Inflections"

    [ root.inspect, "File.expand_path(#{root.inspect})" ].each do |expression|
      create_file "engines/shop/lib/shop.rb", <<~RUBY
        class ShopEngine < Rails::Engine
          config.root = #{expression}
        end
      RUBY
      reader = boot_sources

      assert_not reader.uncertain?
      assert_includes reader.paths, initializer
    end
  end

  test "paths follows direct and aliased engine configuration from an earlier boot load" do
    create_file "config/application.rb", <<~RUBY
      require_relative "../engines/shop/lib/shop"
      Shop::Engine.config.root = File.expand_path("../engines/shop/isolated", __dir__)
      class Shop::Engine
        config.paths["config/initializers"] << "config/extensions"
      end
      configuration = Shop::Engine.config
      paths = configuration.paths["config/initializers"]
      paths << "config/aliases"
    RUBY
    create_file "engines/shop/lib/shop.rb", "module Shop; class Engine < Rails::Engine; end; end"
    extension = create_file "engines/shop/isolated/config/extensions/engine.rb", "Engine"
    aliased = create_file "engines/shop/isolated/config/aliases/extension.rb", "Extension"
    unrelated = create_file "config/extensions/ignored.rb", "Ignored"
    reader = boot_sources

    assert_includes reader.paths, extension
    assert_includes reader.paths, aliased
    assert_not_includes reader.paths, unrelated
    assert_not reader.uncertain?
  end

  test "paths uses the configured Rails application root for default and extra initializers" do
    application = create_file "config/application.rb", <<~RUBY
      class Main < Rails::Application
        config.root = File.expand_path("../application_root", __dir__)
        config.paths["config/initializers"] << "config/extensions"
      end
    RUBY
    standard = create_file "application_root/config/initializers/standard.rb", "Standard"
    extension = create_file "application_root/config/extensions/extension.rb", "Extension"
    create_file "config/initializers/ignored.rb", "Ignored"

    assert_equal [ application, standard, extension ].sort, boot_sources.paths.sort
  end

  test "paths follows the application manifest when Bundler is called by an engine file" do
    create_file "config/application.rb", 'require_relative "../engines/loader/lib/loader"'
    create_file "engines/loader/lib/loader.rb", <<~RUBY
      class Loader < Rails::Engine; end
      Bundler.require
    RUBY
    manifest = create_file "Gemfile", 'gem "shop", path: "engines/shop"'
    other_manifest = create_file "engines/loader/Gemfile", 'gem "other", path: "../other"'
    create_file "engines/shop/lib/shop.rb", "class Shop < Rails::Engine; end"
    create_file "engines/other/lib/other.rb", "class Other < Rails::Engine; end"
    initializer = create_file "engines/shop/config/initializers/loaded.rb", "Loaded"
    ignored = create_file "engines/other/config/initializers/ignored.rb", "Ignored"
    paths = boot_sources.paths

    assert_includes paths, manifest
    assert_includes paths, initializer
    assert_not_includes paths, other_manifest
    assert_not_includes paths, ignored
  end

  test "dependency_roots includes a loaded sibling package and omits disabled packages" do
    Dir.mktmpdir("shop", File.dirname(project.path)) do |directory|
      create_file "config/application.rb", "Bundler.require"
      create_file "Gemfile", <<~RUBY
        gem "shop", path: "../#{File.basename(directory)}"
        gem "disabled", path: "engines/disabled", require: false
      RUBY
      ProjectDirectory.new(directory).create_file "lib/shop.rb", "class ShopEngine < Rails::Engine; end"
      create_file "engines/disabled/lib/disabled.rb", "class DisabledEngine < Rails::Engine; end"
      roots = [ project.path, File.realpath(directory) ]
      projects = RuboCop::Callbacksystems::Rails::BootSources::Projects.new(roots, project_index: nil,
        ruby_version: RUBY_VERSION.to_f)

      assert_equal [ File.realpath(directory) ], boot_sources.dependency_roots
      assert_equal roots.sort, projects.roots
    end
  end

  test "dependency_roots follows possible branches and skips deferred engine declarations" do
    create_file "config/application.rb", <<~RUBY
      require_relative "../engines/catalog/lib/engine"
      require_relative "../engines/deferred/lib/engine"
      require_relative "../engines/disabled/lib/engine"
    RUBY
    create_file "engines/catalog/lib/engine.rb", "class CatalogEngine < Rails::Engine; end if engine_enabled?"
    create_file "engines/deferred/lib/engine.rb", "-> { class DeferredEngine < Rails::Engine; end }"
    create_file "engines/disabled/lib/engine.rb", "class DisabledEngine < Rails::Engine; end if false"

    assert_equal [ project.path_of("engines/catalog") ], boot_sources.dependency_roots
  end

  test "source_trees exposes parsed sources required by an initializer" do
    initializer = 'require_relative "../../lib/configuration"'
    settings = 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    create_file "config/initializers/inflections.rb", initializer
    create_file "lib/configuration.rb", settings

    assert_equal [ initializer, settings ].sort, boot_sources.source_trees.map(&:source).sort
  end

  test "uncertain? preserves a possible initializer directory with an unresolved value" do
    create_file "config/application.rb", <<~RUBY
      config.paths["config/initializers"] << ENV.fetch("INITIALIZERS")
    RUBY

    assert_predicate boot_sources, :uncertain?
  end

  test "uncertain? preserves competing application roots set by environment configuration" do
    create_file "config/application.rb", "class Main < Rails::Application; end"
    create_file "config/environments/production.rb", 'require_relative "production_root"'
    create_file "config/environments/production_root.rb", <<~RUBY
      Rails.application.config.root = File.expand_path("../../production", __dir__)
      Rails.application.config.paths["config/initializers"] << "config/extensions"
    RUBY
    create_file "config/environments/test.rb", <<~RUBY
      Rails.application.config.root = File.expand_path("../../testing", __dir__)
    RUBY
    production = create_file "production/config/initializers/inflections.rb", "ProductionInflections"
    extension = create_file "production/config/extensions/extra.rb", "ProductionExtension"
    testing = create_file "testing/config/initializers/inflections.rb", "TestInflections"
    reader = boot_sources

    [ production, extension, testing ].each { assert_includes reader.paths, it }

    assert_predicate reader, :uncertain?
  end

  test "uncertain? preserves unread gem manifests and their cache paths" do
    create_file "config/application.rb", "Bundler.setup"
    create_file "Gemfile", 'eval_gemfile "bundle/local"'
    missing = project.path_of("bundle/local")
    reader = boot_sources

    assert_predicate reader, :uncertain?
    assert_includes reader.paths, missing

    create_file "Gemfile", "eval_gemfile configuration_path"

    assert_predicate boot_sources, :uncertain?
  end

  test "uncertain? preserves a dynamically selected Bundler manifest" do
    create_file "config/application.rb", <<~RUBY
      ENV["BUNDLE_GEMFILE"] ||= ENV.fetch("MANIFEST")
      require "bundler/setup"
    RUBY

    assert_predicate boot_sources, :uncertain?
  end

  test "uncertain? preserves a conditional Bundler manifest selection" do
    create_file "config/application.rb", <<~RUBY
      ENV["BUNDLE_GEMFILE"] = "./Gemfile.web" if select_web_bundle?
      require "bundler/setup"
    RUBY
    create_file "Gemfile"
    create_file "Gemfile.web"

    assert_predicate boot_sources, :uncertain?
  end

  test "uncertain? preserves manual requires from gems with an opaque path" do
    create_file "Gemfile", <<~RUBY
      gem "tools", path: "engines/tools", require: false
      gem "shop-engine", path: ENV.fetch("SHOP"), require: false
    RUBY
    create_file "engines/tools/lib/tools.rb", "module Tools; end"
    create_file "config/application.rb", 'require "bundler/setup"; require "shop/engine"'

    assert_predicate boot_sources, :uncertain?

    create_file "config/application.rb", 'require "bundler/setup"; require "some_other_feature"'

    assert_not boot_sources.uncertain?
  end

  test "uncertain? refuses to choose between two bundled providers of the same feature" do
    create_file "config/application.rb", "Bundler.require"
    create_file "Gemfile", <<~RUBY
      gem "shop", path: "engines/shop"
      gem "other", path: "engines/other", require: false
    RUBY
    create_file "engines/shop/lib/shop.rb", 'require "shop/engine"'
    first = create_file "engines/shop/lib/shop/engine.rb", "class ShopEngine < Rails::Engine; end"
    second = create_file "engines/other/lib/shop/engine.rb", "class OtherEngine < Rails::Engine; end"
    reader = boot_sources

    assert reader.uncertain?
    assert_includes reader.paths, first
    assert_includes reader.paths, second
    assert_empty reader.dependency_roots
  end

  test "uncertain? preserves a possible engine root it cannot resolve" do
    create_file "config/application.rb", 'require_relative "../engines/shop/lib/shop"'
    assignments = [
      "config.root = environment_root",
      'config.root = ENV.fetch("ENGINE_ROOT")',
      "config.root = File.expand_path",
      'config.root = File.expand_path(ENV.fetch("ENGINE_ROOT"), __dir__)',
      'config.root = File.expand_path("isolated", engine_directory)',
      'config.root = File.expand_path("isolated")',
      'config.root = expand_path("isolated")',
      'config.root = "../isolated"',
      "config.root = File.dirname(__dir__)",
      'config.root = File.expand_path("../isolated", __dir__) if custom_root?'
    ]

    assignments.each do |assignment|
      create_file "engines/shop/lib/shop.rb", <<~RUBY
        class ShopEngine < Rails::Engine
          #{assignment}
        end
      RUBY

      assert boot_sources.uncertain?, assignment
    end
  end

  test "uncertain? preserves a possibly custom initializer glob" do
    create_file "config/application.rb", <<~RUBY
      config.paths.add("config/initializers", with: "config/extensions", glob: ENV.fetch("INITIALIZER_GLOB"))
    RUBY

    assert_predicate boot_sources, :uncertain?
  end

  test "uncertain? preserves initializer paths for unresolved configurations" do
    create_file "config/application.rb", <<~RUBY
      UnknownEngine.config.paths["config/initializers"] << "config/extensions"
      active_engine.config.paths["config/initializers"] << "config/other"
    RUBY

    assert_predicate boot_sources, :uncertain?
  end

  test "uncertain? preserves an assignment to an unresolved owner" do
    create_file "config/application.rb", 'receiver.root = "ordinary"; MissingEngine.config.root = "/custom"'

    assert_predicate boot_sources, :uncertain?
  end

  test "uncertain? preserves opaque autorequires for a local dependency" do
    create_file "config/application.rb", "Bundler.require"
    create_file "Gemfile", 'gem "shop", path: "engines/shop", require: features'

    assert_predicate boot_sources, :uncertain?
  end

  test "uncertain? preserves gemspec load paths it cannot resolve" do
    create_file "config/application.rb", "Bundler.setup"
    create_file "Gemfile", 'gem "shop", path: "engines/shop", require: false'
    specification = "engines/shop/alternate.gemspec"
    declarations = [
      "spec.require_paths = layout", 'spec.require_paths << "runtime"', "spec.require_path = layout",
      'spec.require_paths = ["lib", runtime_directory]'
    ]

    declarations.each do |declaration|
      create_file specification, "Gem::Specification.new { |spec| #{declaration} }"

      assert_predicate boot_sources, :uncertain?
    end
    create_file specification, 'Gem::Specification.new { |spec| spec.require_path = "runtime" }'

    assert_not boot_sources.uncertain?
  end

  test "uncertain? preserves competing gemspecs without a matching filename" do
    create_file "config/application.rb", "Bundler.setup"
    create_file "Gemfile", 'gem "shop", path: "engines/shop", require: false'
    create_file "engines/shop/alternate.gemspec", "Gem::Specification.new { |spec| spec.version = '1.0' }"

    assert_not boot_sources.uncertain?

    create_file "engines/shop/other.gemspec", "Gem::Specification.new { |spec| spec.version = '1.0' }"

    assert_predicate boot_sources, :uncertain?
  end

  test "uncertain? preserves a gemspec without a visible specification block" do
    create_file "config/application.rb", "Bundler.require"
    create_file "Gemfile", 'gem "shop", path: "engines/shop"'
    create_file "engines/shop/shop.gemspec", "load_specification"
    create_file "engines/shop/lib/shop.rb", "class ShopEngine < Rails::Engine; end"
    reader = boot_sources

    assert_predicate reader, :uncertain?
    assert_empty reader.dependency_roots
  end

  test "uncertain? preserves a possible local dependency supplied by a dynamic Gemfile hash" do
    create_file "config/application.rb", "Bundler.require"
    create_file "Gemfile", 'gem "shop", **dependency_options'

    assert_predicate boot_sources, :uncertain?

    create_file "Gemfile", 'gem "shop", **dependency_options, path: "engines/shop"'

    assert_predicate boot_sources, :uncertain?
  end

  test "uncertain? preserves a local dependency whose name or require list is unresolved" do
    create_file "config/application.rb", "Bundler.require"
    create_file "Gemfile", 'gem name, path: "engines/shop"'

    assert_predicate boot_sources, :uncertain?

    create_file "Gemfile", 'gem "shop", path: "engines/shop", require: ["shop", extra]'

    assert_predicate boot_sources, :uncertain?
  end

  test "uncertain? preserves the local dependency in an unfinished Gemfile declaration" do
    create_file "config/application.rb", "Bundler.require"
    create_file "Gemfile", <<~RUBY
      path "engines/shop" do
        gem
      end
    RUBY

    assert_predicate boot_sources, :uncertain?
  end

  private
    def boot_sources(project_index: nil)
      RuboCop::Callbacksystems::Rails::BootSources.new(project.path, ruby_version: RUBY_VERSION.to_f, project_index:)
    end
end

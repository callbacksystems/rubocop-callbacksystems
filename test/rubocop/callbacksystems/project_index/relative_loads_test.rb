require "test_helper"

class RuboCop::Callbacksystems::ProjectIndex::RelativeLoadsTest < ActiveSupport::TestCase
  include TemporaryProject

  test "kind_of resolves Kernel through constant aliases and namespaces" do
    source = <<~RUBY
      SourceLoader = ::Kernel
      Loader = SourceLoader
      module App
        module Kernel; end
        Loader.public_send(:load, "file.rb")
        Kernel.load("file.rb")
      end
    RUBY
    path = create_file "boot.rb", source
    index = RuboCop::ProjectIndexLoader.build_index([ path ])
    owners = RuboCop::Callbacksystems::ProjectIndex::MutationOwners.new(index)
    tree = RuboCop::AST::ProcessedSource.new(source, RUBY_VERSION.to_f, path).ast

    kinds = tree.each_node(:send).map do |call|
      invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(call)
      RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.kind_of(invocation, owners:)
    end

    assert_equal [ :load, nil ], kinds
  end

  test "kind_for recognizes Kernel loads and distinguishes repeatable operations" do
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads

    assert_equal :require, loads.kind_for(:require, kernel_receiver: true)
    assert_equal :require, loads.kind_for(:require_relative, kernel_receiver: true)
    assert_equal :load, loads.kind_for(:load, kernel_receiver: true)
    assert_nil loads.kind_for(:load, kernel_receiver: false)
    assert_nil loads.kind_for(:restore, kernel_receiver: true)
  end

  test "precedes? compares sites in actual load order and leaves independent roots uncertain" do
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    independent = create_file "unrelated.rb", "class Unrelated; end"
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, independent ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

    assert loads.precedes?(class_at(base), later: class_at(child))
    assert_equal false, loads.precedes?(class_at(child), later: class_at(base))
    assert_nil loads.precedes?(class_at(independent), later: class_at(child))
  end

  test "precedes? returns no ordering when two entry points load the same files in opposite orders" do
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    first = create_file "first.rb", "class First; end"
    second = create_file "second.rb", "class Second; end"
    direct = create_file "direct.rb", 'require_relative "first"; require_relative "second"'
    reversed = create_file "reversed.rb", 'require_relative "second"; require_relative "first"'
    index = RuboCop::ProjectIndexLoader.build_index([ first, second, direct, reversed ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

    assert_nil loads.precedes?(class_at(first), later: class_at(second))
  end

  test "orders_for retains all entry points and follows each through nested and repeated requires" do
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    paths = files.map { |path, source| create_file(path, source) }
    index = RuboCop::ProjectIndexLoader.build_index(paths)
    requested = paths.take(3).freeze
    orders = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index).orders_for(requested)

    assert_equal [
      [ "module Safe; end", "module Writing; end", "class Controller; end" ],
      [ "module Writing; end", "module Safe; end", "class Controller; end" ]
    ], orders.map { it.map(&:source) }.sort
  end

  test "orders_for does not infer that a dynamic require loads a particular file" do
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    entry = create_file "entry.rb", 'require_relative ENV.fetch("INITIALIZER")'
    initializer = create_file "initializer.rb", "class Setup; end"
    index = RuboCop::ProjectIndexLoader.build_index([ entry, initializer ])
    orders = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index).orders_for([ entry, initializer ])

    assert_equal [ [ "class Setup; end" ], [ 'require_relative ENV.fetch("INITIALIZER")' ] ],
      orders.map { it.map(&:source) }.sort
  end

  test "orders_for stops at a file-level return and omits the requires after it" do
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    base = create_file "base.rb", "class Base; end; return; require_relative 'other'; class Unreachable; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    other = create_file "other.rb", "class Other; end"
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, other ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

    assert_equal [ [ "class Base; end", "class Child < Base; end" ], [ "class Other; end" ] ],
      loads.orders_for([ child, other ]).map { it.map(&:source) }
    assert_nil loads.precedes?(class_at(other), later: class_at(child))
  end

  test "orders_for leaves a relative load uncertain when require may have preloaded the file" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    boot = create_file "boot.rb", "require 'base'; require_relative 'child'"
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

    assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for recognizes an absolute require despite other load path entries" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", <<~RUBY
      require "unrelated"
      require #{project.path_of("external.rb").inspect}
      require #{base.inspect}
      class Child < Base; end
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ base, child ])

    assert RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for accounts for Kernel and conditional preloads" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    [
      "Kernel.require 'base'",
      "Kernel.public_send(:require, 'base')",
      "Kernel.method(:require).call('base')",
      "preload = -> { require 'base' }; preload.call",
      "require 'base' if true",
      "require 'base' if load_base?",
      "require 'base' unless false"
    ].each do |preload|
      boot = create_file "boot.rb", "#{preload}; require_relative 'child'"
      index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

      assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
        .precedes?(class_at(base), later: class_at(child))
    end
  end

  test "orders_for leaves a reachable repeatable load unresolved" do
    before = create_file "before.rb", "class Before; end"
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"

    [
      'Kernel.load(File.join(__dir__, "child.rb"))',
      'Kernel.public_send(:load, File.join(__dir__, "child.rb"))',
      'Loader = ::Kernel; Loader.load(File.join(__dir__, "child.rb"))',
      'load(File.join(__dir__, "child.rb"), true)',
      'def preload = load(File.join(__dir__, "child.rb")); preload'
    ].each do |preload|
      boot = create_file "boot.rb", "#{preload}; require_relative 'before'; require_relative 'child'"
      index = RuboCop::ProjectIndexLoader.build_index([ before, base, child, boot ])
      loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

      assert_nil loads.precedes?(class_at(before), later: class_at(base))
    end
  end

  test "orders_for finds an entry point that loads an indexed file by absolute path" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    boot = create_file "boot.rb", "load(#{child.inspect}, true)"
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

    assert_nil loads.precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for retains order when a load is unreachable or belongs to another receiver" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    boot = create_file "boot.rb", <<~RUBY
      relation.load
      Kernel.load("other.rb") if false
      require_relative "child"
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

    assert loads.precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for follows helpers called before a relative load and ignores an unused or recursive helper" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    helper = "def self.preload; again if repeated?; require 'base'; end; def again = preload; def repeated? = false"
    boot = create_file "boot.rb", "#{helper}; require_relative 'child'"
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

    assert RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))

    boot = create_file "boot.rb", "#{helper}; preload; require_relative 'child'"
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

    assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for follows qualified singleton helpers and their implicit calls" do
    before = create_file "before.rb", "class Before; end"
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    helper = create_file "helper.rb", <<~RUBY
      module EarlyLoader
        class << self
          def read(path) = load_feature(path)
        end

        def read(path); end
      end
      def EarlyLoader.load_feature(path) = Kernel.load(path)

      module UnrelatedLoader
        def self.read(path); end
      end
      dynamic = Module.new
      module dynamic::UnrelatedLoader
        def self.read(path) = load(path)
      end
      Loader = EarlyLoader
    RUBY
    calls = [ "Loader.public_send(:read, path)", "UnrelatedLoader.read(path)" ]
    orders = calls.map do |call|
      boot = create_file "boot.rb", <<~RUBY
        require_relative "helper"
        #{call}
        require_relative "before"
        require_relative "child"
      RUBY
      index = RuboCop::ProjectIndexLoader.build_index([ before, base, child, boot, helper ])
      loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

      loads.precedes?(class_at(before), later: class_at(base))
    end

    assert_equal [ nil, true ], orders
  end

  test "orders_for gives singleton helper methods precedence over later Object methods" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    [
      "def self.preload(path) = require(path)",
      "class << self; def preload(path) = require(path); end"
    ].each do |helper|
      boot = create_file "boot.rb", <<~RUBY
        #{helper}
        def preload(path) = false
        preload("base")
        require_relative "child"
      RUBY
      index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

      assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
        .precedes?(class_at(base), later: class_at(child))
    end
  end

  test "orders_for follows an invoked helper's omitted defaults but skips its supplied defaults" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    helper = <<~RUBY
      def preload(loaded = require("base"), configured: require("base")); end
    RUBY

    [ "preload(configured: true)", "preload(true)", "preload(*unknown, configured: true)" ].each do |call|
      boot = create_file "boot.rb", "#{helper}; #{call}; require_relative 'child'"
      index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

      assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
        .precedes?(class_at(base), later: class_at(child))
    end

    boot = create_file "boot.rb", "#{helper}; preload(true, configured: true); require_relative 'child'"
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

    assert RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for ignores preloads in unreachable branches" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    boot = create_file "boot.rb", "require 'base' if false; require_relative 'child'"
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

    assert RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for leaves a locally shadowed require_relative unresolved" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", <<~RUBY
      def self.require_relative(*) = false
      require_relative "base"
      class Child; end
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ base, child ])

    assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for carries a loader override through nested requires" do
    base = create_file "base.rb", "class Base; end"
    override = create_file "override.rb", "def self.require_relative(name); end"
    setup = create_file "setup.rb", 'require_relative "override"'
    child = create_file "child.rb", <<~RUBY
      require_relative "setup"
      require_relative "base"
      class Child; end
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ base, override, setup, child ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

    assert_nil loads.precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for distinguishes the Kernel loader from a method installed on another receiver" do
    base = create_file "base.rb", "class Base; end"
    policy = create_file "policy.rb", "def LoadingPolicy.require_relative(name); end"
    child = create_file "child.rb", <<~RUBY
      require_relative "policy"
      require_relative "base"
      class Child; end
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ base, policy, child ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

    assert loads.precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for ignores invalid literal paths in a rescued load and follows later requires" do
    entry = create_file "entry.rb", <<~'RUBY'
      begin
        require_relative "invalid\0path"
      rescue ArgumentError
      end
      require_relative "base"
      class Entry; end
    RUBY
    base = create_file "base.rb", "class Base; end"
    index = RuboCop::ProjectIndexLoader.build_index([ entry, base ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

    assert loads.precedes?(class_at(base), later: class_at(entry))
  end

  test "orders_for stops at a guaranteed file guard" do
    base = create_file "base.rb", "class Base; end; disabled = true; return if disabled; require_relative 'other'"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    other = create_file "other.rb", "class Other; end"
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, other ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

    assert_nil loads.precedes?(class_at(other), later: class_at(child))
  end

  test "orders_for propagates literal helper arguments and omitted optional defaults" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    boot = create_file "boot.rb", <<~RUBY
      def load_entry(path) = load_feature(path)
      def load_feature(label = "unused", path) = require(path)
      load_entry("base")
      require_relative "child"
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

    assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))

    fallback = create_file "fallback.rb", <<~RUBY
      def load_feature(path = "base") = require(path)
      load_feature
      require_relative "child"
    RUBY
    fallback_index = RuboCop::ProjectIndexLoader.build_index([ base, child, fallback ])

    assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(fallback_index)
      .precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for propagates supplied keyword arguments through a helper's keyword arguments" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    boot = create_file "boot.rb", <<~RUBY
      def load_entry(path:) = load_feature("unused", "extra", file: path)
      def load_feature(label, *labels, file:) = require(file)
      load_entry(path: "base")
      require_relative "child"
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

    assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for reads literal keyword splats and keyword defaults" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"

    [ "load_feature", 'load_feature(**{ path: "base" })' ].each do |call|
      boot = create_file "boot.rb", <<~RUBY
        def load_feature(path: "base") = require(path)
        #{call}
        require_relative "child"
      RUBY
      index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

      assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
        .precedes?(class_at(base), later: class_at(child))
    end
  end

  test "orders_for resolves positional and keyword defaults from earlier parameters of the loaded helper" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    boot = create_file "boot.rb", <<~RUBY
      require_relative "setup"
      load_feature("base")
      require_relative "child"
    RUBY

    [ "path, feature = path", "path, feature: path" ].each do |parameters|
      setup = create_file "setup.rb", "def load_feature(#{parameters}) = require(feature)"
      index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot, setup ])

      assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
        .precedes?(class_at(base), later: class_at(child))
    end
  end

  test "orders_for uses a bound default when a nested loader evaluates another default" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    boot = create_file "boot.rb", <<~RUBY
      def load_entry(path, feature: path) = load_feature(feature)
      def load_feature(path, loaded = require(path)); end
      load_entry("base")
      require_relative "child"
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

    assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for propagates literal options accessed by symbol on a keyword rest argument" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"

    [ "options.fetch(:path)", "options[:path]" ].each do |access|
      boot = create_file "boot.rb", <<~RUBY
        def load_feature(label:, **options) = require(#{access})
        load_feature(label: "unused", path: "base")
        require_relative "child"
      RUBY
      index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

      assert_nil RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
        .precedes?(class_at(base), later: class_at(child))
    end
  end

  test "orders_for does not infer a feature from opaque keyword inputs or a positional hash" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    boot = create_file "boot.rb", <<~RUBY
      def load_feature(path: "base") = require(path)
      def load_rest(**options) = require(options[key_name])
      def load_braced(path:) = require(path)
      load_feature(path: "base", **extra)
      load_braced({ path: "base" }) if enabled?
      load_rest(path: "base", **extra)
      require_relative "child"
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

    assert RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for leaves unknown helper arguments unresolved" do
    base = create_file "base.rb", "class Base; end"
    child = create_file "child.rb", "require_relative 'base'; class Child < Base; end"
    boot = create_file "boot.rb", <<~RUBY
      def load_feature(path) = require(path)
      load_feature(initializer_name)
      load_feature if enabled?
      require_relative "child"
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ base, child, boot ])

    assert RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
      .precedes?(class_at(base), later: class_at(child))
  end

  test "orders_for stops before a relative load after every path through rescue returns" do
    guarded = create_file "guarded.rb", <<~RUBY
      class Base; end
      begin
        return
      rescue StandardError
        return
      end
      require_relative "patch"
    RUBY
    child = create_file "child.rb", 'require_relative "guarded"; class Child < Base; end'
    patch = create_file "patch.rb", "class Patch; end"
    index = RuboCop::ProjectIndexLoader.build_index([ guarded, child, patch ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)

    assert_nil loads.precedes?(class_at(patch), later: class_at(child))
  end

  test "literal_required_path resolves indexed relative and absolute features without searching the load path" do
    target = create_file "target.rb", "class Target; end"
    entry = create_file "entry.rb", <<~RUBY
      require_relative "target"
      Kernel.require(#{target.inspect})
      require "target"
      require_relative "missing"
      Kernel.load(#{target.inspect})
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ target, entry ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
    source = RuboCop::AST::ProcessedSource.new(File.read(entry), RUBY_VERSION.to_f, entry)

    assert_equal [ target, target, nil, nil, nil ], source.ast.children.map { loads.literal_required_path(it) }
  end

  test "literal_required_path selects Ruby features using require extension rules" do
    target = create_file "target.rb", "class Target; end"
    extensionless = create_file "target", "raise 'wrong feature'"
    double_extension = create_file "double.rb.rb", "raise 'wrong extension'"
    native_name = create_file "native.so.rb", "raise 'wrong extension'"
    entry = create_file "entry.rb", <<~RUBY
      require_relative "target"
      require_relative "double.rb"
      require_relative "native.so"
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ target, extensionless, double_extension, native_name, entry ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
    source = RuboCop::AST::ProcessedSource.new(File.read(entry), RUBY_VERSION.to_f, entry)

    assert_equal [ target, nil, nil ], source.ast.children.map { loads.literal_required_path(it) }
  end

  test "literal_required_path can read an explicit load outside the index" do
    source = 'Kernel.require_relative("engine")'
    entry = create_file "boot.rb", source
    engine = create_file "engine.rb", "class Engine; end"
    index = RuboCop::ProjectIndexLoader.build_index([ entry ])
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(index)
    call = RuboCop::AST::ProcessedSource.new(source, RUBY_VERSION.to_f, entry).ast

    assert_nil loads.literal_required_path(call)
    assert_equal engine, loads.literal_required_path(call, indexed_only: false)
    assert_equal engine, RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.new(nil)
      .literal_required_path(call, indexed_only: false)
  end

  test "literal_required_paths finds literal features on the supplied load paths" do
    first = create_file "first/lib/catalog/engine.rb", "class First; end"
    second = create_file "second/lib/catalog/engine.rb", "class Second; end"
    entry = create_file "entry.rb", <<~'RUBY'
      require "catalog/engine"
      require "./catalog/engine"
      require_relative "first/lib/catalog/engine"
      require "catalog/missing"
      require "catalog/../../../entry"
      require "invalid\0feature"
      File.read("catalog/engine")
    RUBY
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.new(nil)
    calls = RuboCop::AST::ProcessedSource.new(File.read(entry), RUBY_VERSION.to_f, entry).ast.children
    load_paths = %w[ first/lib second/lib ].map { project.path_of(it) }

    assert_equal [ [ first, second ], [], [ first ], [], [], [], [] ],
      calls.map { loads.literal_required_paths(it, load_paths:) }
  end

  test "literal_requirement? distinguishes an ordinary named feature from other loads" do
    entry = create_file "boot.rb", <<~RUBY
      require "bundler/setup"
      Kernel.require("bundler/setup.rb")
      require_relative "bundler/setup"
      require feature
      Bundler.require("bundler/setup")
    RUBY
    calls = RuboCop::AST::ProcessedSource.new(File.read(entry), RUBY_VERSION.to_f, entry).ast.children
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.new(nil)

    assert_equal [ true, true, false, false, false ],
      calls.map { loads.literal_requirement?(it, feature: "bundler/setup.rb") }
  end

  test "literal_required_feature names only requires resolved through the load path" do
    entry = create_file "boot.rb", <<~RUBY
      require "shop/engine"
      require "./shop/engine"
      require "/shop/engine"
      require_relative "shop/engine"
    RUBY
    loads = RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.new(nil)
    calls = RuboCop::AST::ProcessedSource.new(File.read(entry), RUBY_VERSION.to_f, entry).ast.children

    assert_equal [ "shop/engine.rb", nil, nil, nil ], calls.map { loads.literal_required_feature(it) }
  end

  private
    def class_at(path)
      RuboCop::AST::ProcessedSource.new(File.read(path), RUBY_VERSION.to_f, path).ast.each_node(:class).first
    end

    def files
      {
        "writing.rb" => "module Writing; end",
        "safe.rb" => "module Safe; end",
        "controller.rb" => 'require_relative "safe.rb"; require_relative "writing"; class Controller; end',
        "helper.rb" => 'require_relative "writing"; require_relative "preload"',
        "preload.rb" => 'require_relative "helper"; require_relative "controller"',
        "direct.rb" => 'require_relative "controller"',
        "boot.rb" => 'require_relative "helper"'
      }
    end
end

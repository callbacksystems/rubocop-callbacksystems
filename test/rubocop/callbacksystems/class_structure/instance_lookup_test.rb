require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::InstanceLookupTest < HelpersTestCase
  include TemporaryProject

  test "unordered_class_fragments isolates a reopening with no proven load order" do
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    controller = create_file "lib/controller.rb", "class Controller; end"
    patch = create_file "lib/patch.rb", "class Controller; def show = nil; end"
    index = RuboCop::ProjectIndexLoader.build_index([ controller, patch ])
    root = RuboCop::ProcessedSource.from_file(controller, RUBY_VERSION.to_f).ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: index)
    lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new([ root ], declarations:)

    assert_equal [ root ], lookup.class_fragments_in_order
    assert_equal [ patch ], lookup.unordered_class_fragments.map { it.source_range.source_buffer.name }
  end

  test "class_fragments_in_order keeps same-file reopenings after the derived class" do
    root = processed_source("class Parent; end; class Child < Parent; end; class Parent; end").ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    _, child = declarations.local_definitions
    lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup
      .new(declarations.hierarchy_of(child), declarations:)

    assert_equal declarations.local_definitions, lookup.class_fragments_in_order
  end

  test "fragment_order_known? follows literal loads and ignores duplicate loads of a file" do
    lookup, mixin = indexed_lookup <<~RUBY
      require_relative "second"
      require_relative "first.rb"
      require_relative "second"
      require_relative "unrelated"

      class Controller
        include Shared
      end
    RUBY

    assert lookup.fragment_order_known?(mixin)
    assert_equal %i[ Controller Shared First Second ], lookup.owners.map { it.identifier.short_name }
    assert_empty lookup.unordered_mixins
  end

  test "unordered_mixins identifies the alternatives when no load order is visible" do
    lookup, mixin = indexed_lookup "class Controller; include Shared; end"

    assert_not lookup.fragment_order_known?(mixin)
    assert_equal [ [ [ :First ], [ :Second ] ] ], lookup.unordered_mixins.map { |groups|
      groups.map { it.map { it.identifier.short_name } }
    }
  end

  test "owners follows nested mixins and the precedence of repeated includes and prepends" do
    root = processed_source(<<~RUBY).ast
      module Shared; end
      module Earlier; end
      module Latest
        include Shared, Earlier
      end
      class Parent
        include Shared
      end
      class Included < Parent
        include Latest
      end
      class Local
        include Shared
        include Latest
      end
      class Prepended < Parent
        prepend Latest
        prepend Shared
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    _, _, _, _, included, local, prepended = declarations.local_definitions

    assert_equal %i[ Included Latest Earlier Parent Shared ], owners_of(included, declarations:)
    assert_equal %i[ Local Latest Shared Earlier ], owners_of(local, declarations:)
    assert_equal %i[ Latest Shared Earlier Prepended Parent Shared ], owners_of(prepended, declarations:)
  end

  test "owners terminates cyclic module declarations" do
    root = processed_source(<<~RUBY).ast
      module First
        include Second
      end
      module Second
        prepend First
      end
      class Owner
        include First
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)

    assert_equal %i[ Owner First Second ], owners_of(declarations.local_definitions.last, declarations:)
  end

  test "at includes only the mixins present at the lookup site" do
    root = processed_source(<<~RUBY).ast
      module Later; end
      module Earlier; end
      module Included; end
      class Parent; end
      class Controller < Parent
        prepend Earlier
        include Included
        alias_method :refresh, :snapshot
        prepend Later
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    controller = declarations.local_definitions.last
    lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new([ controller ], declarations:)
    owners = lookup.at(controller.body.children.third).owners

    assert_equal %i[ Earlier Controller Included Parent ], owners.map { it.identifier.short_name }
  end

  test "dispatch_order_known_at? scopes a conditional prepend to the methods it can replace" do
    ast = processed_source(<<~RUBY).ast
      module Hook; end
      class Parent
        prepend Hook unless ancestors.include?(Hook)
      end
      class Child < Parent; end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
    hook, _, child = declarations.local_definitions
    lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup
      .new(declarations.hierarchy_of(child), declarations:)

    assert lookup.dispatch_order_known_at?(0) { it.equal?(hook) }
    assert_not lookup.dispatch_order_known_at?(1) { it.equal?(hook) }
    assert lookup.dispatch_order_known_at?(1) { false }
  end

  test "dispatch_order_known_at? accounts for prepended modules with an unknown dependency" do
    ast = processed_source(<<~RUBY).ast
      module Hook
        prepend runtime_extension
      end
      class Controller
        prepend Hook if enabled?
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
    controller = declarations.local_definitions.last
    lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new([ controller ], declarations:)

    assert_not lookup.dispatch_order_known_at?(0) { false }
  end

  test "dispatch_order_known_at? treats prepend hooks as possible method installations" do
    [
      "def self.prepended(host); host.define_method(:index) { head(:ok) }; end",
      "extend ActiveSupport::Concern; prepended { define_method(:index) { head(:ok) } }"
    ].each do |hook|
      ast = processed_source(<<~RUBY).ast
        module Hook
          #{hook}
        end
        class Controller
          prepend Hook if enabled?
        end
      RUBY
      declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
      controller = declarations.local_definitions.last
      lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new([ controller ], declarations:)

      assert_not lookup.dispatch_order_known_at?(0) { false }
    end
  end

  test "precedes? compares statement boundaries within a file" do
    root = processed_source("class Controller; def first; end; def second; end; end").ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new([ root ], declarations:)
    first, second = root.body.children

    assert lookup.precedes?(first, later: second)
    assert_not lookup.precedes?(second, later: first)
  end

  test "precedes? leaves the order of unrelated files unknown without an index" do
    root = processed_source("class Controller; def first; end; end").ast
    unrelated = processed_source("class Other; def second; end; end").ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new([ root ], declarations:)

    assert_nil lookup.precedes?(root.body, later: unrelated.body)
  end

  test "positions_of_fragment keeps both occurrences of a module prepended at different levels" do
    ast = processed_source(<<~RUBY).ast
      module Hook; end
      class Parent; prepend Hook; end
      class Child < Parent; prepend Hook; end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
    hook, _, child = declarations.local_definitions
    lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup
      .new(declarations.hierarchy_of(child), declarations:)

    assert_equal [ 0, 2 ], lookup.positions_of_fragment(hook)
  end

  test "fragments_of orders module and class reopenings in the same source" do
    root = processed_source(<<~RUBY).ast
      module Example
        def original = nil
      end
      module Example
        def replacement = nil
      end
      class Controller
        include Example
      end
      class Controller
        def show = nil
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    original, reopening, controller, controller_reopening = declarations.local_definitions
    lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new([ controller ], declarations:)

    assert_equal [ original, reopening ], lookup.fragments_of(reopening)
    assert_equal [ controller, controller_reopening ], lookup.fragments_of(controller)
    assert_equal %i[ Controller Example ], lookup.owners.map { it.identifier.short_name }
  end

  test "fragments_of keeps the temporal lookup boundary for ancestor and receiver classes" do
    root = processed_source(<<~RUBY).ast
      class Parent
        def initial = nil
      end
      class Child < Parent
        validates :name, presence: true
      end
      class Parent; end
      class Child; end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    parent, child = declarations.local_definitions
    lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new \
      [ child, parent ], declarations:, before: child.body

    assert_equal [ child ], lookup.fragments_of(child)
    assert_equal [ parent ], lookup.fragments_of(parent)
  end

  private
    def indexed_lookup(source)
      controller = create_file "lib/controller.rb", source
      first = create_file "lib/first.rb", "module First; end; module Shared; include First; end"
      second = create_file "lib/second.rb", "module Second; end; module Shared; include Second; end"
      flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

      lookup_for(controller, index: RuboCop::ProjectIndexLoader.build_index([ controller, first, second ]))
    end

    def lookup_for(path, index:)
      root = RuboCop::ProcessedSource.new(File.read(path), RUBY_VERSION.to_f, path).ast
      declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: index)
      controller = declarations.local_definitions.first
      [
        RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new([ controller ], declarations:),
        declarations.included_modules_of(controller).first
      ]
    end

    def owners_of(node, declarations:)
      RuboCop::Callbacksystems::ClassStructure::InstanceLookup
        .new(declarations.hierarchy_of(node), declarations:).owners.map { it.identifier.short_name }
    end
end

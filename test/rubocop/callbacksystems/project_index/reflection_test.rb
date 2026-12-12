require "test_helper"

class RuboCop::Callbacksystems::ProjectIndex::ReflectionTest < ActiveSupport::TestCase
  include TemporaryProject

  MODELS = <<~RUBY
    module Outer
      class Target; end
    end
    module Other
      class Target; end
    end
  RUBY

  test "constant_lookup_of reads direct and bound constant lookups and enumerations" do
    reflection = RuboCop::Callbacksystems::ProjectIndex::Reflection
    source = "const_get(:Target); method(:const_defined?).call(:Target); Other.constants; Other.new"
    first, second, third, unrelated = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f).ast.children

    assert reflection.constant_lookup_of(first).method?(:const_get)
    assert reflection.constant_lookup_of(second).method?(:const_defined?)
    assert reflection.constant_lookup_of(third).method?(:constants)
    assert_nil reflection.constant_lookup_of(unrelated)
    assert_nil reflection.constant_lookup_of(nil)
  end

  test "class_uses_known? distinguishes literal lookups within different namespaces" do
    reflection, index = reading_of(<<~RUBY)
      namespace = Other
      namespace.public_send(:const_get, :Target, false)
      Other.const_get("::Other::Target", false)
    RUBY

    assert reflection.class_uses_known?(index["Outer::Target"])
    assert_not reflection.class_uses_known?(index["Other::Target"])
  end

  test "class_uses_known? retains inherited and qualified relative lookup candidates" do
    reflection, index = reading_of(<<~RUBY)
      Other.const_get("Outer::Target")
    RUBY

    assert_not reflection.class_uses_known?(index["Outer::Target"])
    assert reflection.class_uses_known?(index["Other::Target"])
  end

  test "class_uses_known? limits descendant enumeration to relevant ancestors" do
    reflection, index = reading_of(<<~RUBY)
      class Outer::Leaf < Outer::Target; end
      Outer::Target.subclasses
    RUBY

    assert_not reflection.class_uses_known?(index["Outer::Leaf"])
    assert reflection.class_uses_known?(index["Other::Target"])
  end

  test "class_uses_known? treats unknown serialization and object enumeration as uses" do
    sources = [
      "Marshal.restore(payload)", "serializer = Marshal; serializer.load(payload)", "ObjectSpace.each_object(Class)",
      "YAML.unsafe_load(payload)", "Other.constants", "Other.method(:const_get)", "Other.public_method(selector)"
    ]

    sources.each do |source|
      reflection, index = reading_of(source)

      assert_not reflection.class_uses_known?(index["Outer::Target"]), source
    end
  end

  test "class_uses_known? scopes direct enumeration and literal constantize" do
    reflection, index = reading_of(<<~RUBY)
      Other.constants(false)
      "Other::Target".safe_constantize
      reader.load(payload)
      reader.public_method(:name)
      reader.send(:name)
    RUBY

    assert reflection.class_uses_known?(index["Outer::Target"])
    assert_not reflection.class_uses_known?(index["Other::Target"])
  end

  test "class_uses_known? recognizes dynamic namespace reads without losing the final name" do
    reflection, index = reading_of("namespace::Target\n")

    assert_not reflection.class_uses_known?(index["Outer::Target"])
    assert reflection.class_uses_known?(index["Outer"])
  end

  test "class_uses_known? preserves unknown uses of aliases of constant reflection" do
    examples = [
      "class << Outer; alias locate const_get; end",
      "Outer.singleton_class.alias_method :locate, :const_defined?",
      "Outer.singleton_class.public_send(:alias_method, :locate, :constants)"
    ]

    examples.each do |source|
      reflection, index = reading_of(source)

      assert_not reflection.class_uses_known?(index["Outer::Target"]), source
      assert reflection.bindings_known?([ "Outer::Target" ]), source
    end
  end

  test "class_uses_known? ignores ancestry changes when they cannot themselves expose the class" do
    reflection, index = reading_of("Outer.include(get_mixin)\n")

    assert reflection.class_uses_known?(index["Outer::Target"])
  end

  test "class_uses_known? keeps a possible class use when the indexed file disappears" do
    reflection, index, path = reading_of("Other.const_get(key)\n")
    File.unlink(path)

    assert_not reflection.class_uses_known?(index["Outer::Target"])
  end

  test "class_uses_known? keeps a possible class use when reflection is in a file with invalid syntax" do
    reflection, index = reading_of("Object.const_get(\n")

    assert_not reflection.class_uses_known?(index["Outer::Target"])
  end

  test "class_uses_known? recognizes an ancestor supplied by a reflective lookup" do
    reflection, index = reading_of('class Child < Object.const_get("::Other::Target"); end')

    assert reflection.class_uses_known?(index["Outer::Target"])
    assert_not reflection.class_uses_known?(index["Other::Target"])
  end

  test "class_uses_known? recognizes reflective lookup on a local namespace in a superclass expression" do
    reflection, index = reading_of(<<~RUBY)
      owner = Other
      class Child < owner.const_get(:Target, false); end
    RUBY

    assert reflection.class_uses_known?(index["Outer::Target"])
    assert_not reflection.class_uses_known?(index["Other::Target"])
  end

  test "class_uses_known? retains unknown targets for missing and malformed lookup names" do
    [ "Other.const_get", "Other.const_get(:bad_name)", 'Other.const_get("\xFF")', "load(payload)" ].each do |source|
      reflection, index = reading_of(source)

      if source.start_with?("Other")
        assert_not reflection.class_uses_known?(index["Outer::Target"]), source
      else
        assert reflection.class_uses_known?(index["Outer::Target"])
      end
    end
  end

  test "dependency_evidence compares positions within one line" do
    source = "Object.const_get(:Other); class Target; end; class Uncertain; Object.const_get(key); end\n"
    reflection, _index, path = reading_of(source)
    processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)
    target, uncertain = processed_source.ast.each_node(:class).to_a

    assert_equal :known, reflection.dependency_evidence([ target ], source: processed_source)
    assert_equal :reflection, reflection.dependency_evidence([ uncertain ], source: processed_source)
  end

  test "dependency_evidence follows reflective lookups through calls and terminates on recursive helpers" do
    source = <<~RUBY
      module Workbook
        def self.lookup(name) = const_get(name)
        def self.register(name) = lookup(name)

        def self.prepare(depth)
          prepare(depth - 1) if depth.positive?
          Object.new
        end

        class Catalog
          Workbook.register(:Item)
        end

        class Unrelated
          Workbook.prepare(2)
        end
      end
    RUBY
    reflection, _index, path = reading_of(source)
    processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)
    catalog, unrelated = processed_source.ast.each_node(:class).to_a

    names = [ "Workbook::Item" ]

    assert_equal :reflection, reflection.dependency_evidence([ catalog ], source: processed_source, names:)
    assert_equal :known, reflection.dependency_evidence([ unrelated ], source: processed_source, names:)
  end

  test "dependency_evidence follows constructor calls to the initializer" do
    source = <<~RUBY
      class Registry
        def initialize
          Workbook.const_get(:Item, false)
        end
      end

      class Catalog
        Registry.new
      end
    RUBY
    reflection, _index, path = reading_of(source)
    processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)

    evidence = reflection.dependency_evidence \
      [ processed_source.ast.children.last ], source: processed_source, names: [ "Workbook::Item" ]

    assert_equal :reflection, evidence
  end

  test "dependency_evidence distinguishes an unrelated top-level lookup from a deferred lookup" do
    source = <<~RUBY
      module Workbook
        module Formatting; end

        const_get(:Item, false)

        class Catalog
          include Formatting
        end
      end
    RUBY
    reflection, _index, path = reading_of(source)
    processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)

    evidence = reflection.dependency_evidence \
      [ processed_source.ast.body.children.last ], source: processed_source, names: [ "Workbook::Item" ]

    assert_equal :known, evidence
  end

  test "dependency_evidence finds top-level effects through a chain of literal relative loads" do
    source = <<~RUBY
      class Catalog
        require_relative "catalog_setup"
      end
    RUBY
    files = {
      "lib/catalog_setup.rb" => "require_relative 'registrations'\n",
      "lib/registrations.rb" => "require_relative 'catalog_setup'\nWorkbook.const_get(:Item, false)\n"
    }
    reflection, _index, path = reading_of(source, files:)
    processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)

    evidence = reflection.dependency_evidence \
      [ processed_source.ast ], source: processed_source, names: [ "Workbook::Item" ]

    assert_equal :reflection, evidence
  end

  test "dependency_evidence follows invoked closures in required files" do
    source = <<~RUBY
      class Catalog
        require_relative "catalog_setup"
      end
    RUBY
    setup = "register = -> { Workbook.const_get(:Item, false) }\nregister.call"
    reflection, _index, path = reading_of(source, files: { "lib/catalog_setup.rb" => setup })
    processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)

    evidence = reflection.dependency_evidence \
      [ processed_source.ast ], source: processed_source, names: [ "Workbook::Item" ]

    assert_equal :reflection, evidence
  end

  test "dependency_evidence retains order changes when the literal load cannot reach the relevant lookup" do
    source = <<~RUBY
      class Catalog
        require_relative "catalog_setup"
      end
    RUBY
    files = {
      "lib/catalog_setup.rb" => "def on_request = Workbook.const_get(:Item, false)\n" \
        "deferred = -> { Workbook.const_get(:Item, false) }\n",
      "lib/unrelated.rb" => "Workbook.const_get(:Item, false)\n"
    }
    reflection, _index, path = reading_of(source, files:)
    processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)

    evidence = reflection.dependency_evidence \
      [ processed_source.ast ], source: processed_source, names: [ "Workbook::Item" ]

    assert_equal :known, evidence
  end

  test "dependency_evidence keeps a relevant external lookup unresolved for a dynamic relative load" do
    source = <<~RUBY
      class Catalog
        require_relative setup_path
      end
    RUBY
    files = { "lib/catalog_setup.rb" => "Workbook.const_get(:Item, false)\n" }
    reflection, _index, path = reading_of(source, files:)
    processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)

    evidence = reflection.dependency_evidence \
      [ processed_source.ast ], source: processed_source, names: [ "Workbook::Item" ]

    assert_equal :unresolved_load, evidence
  end

  test "dependency_evidence follows a literal require_relative through a Kernel constant alias" do
    source = <<~RUBY
      SourceLoader = ::Kernel
      class Catalog
        SourceLoader.require_relative "catalog_setup"
      end
    RUBY
    lookup = "Workbook.const_get(:Item, false)"
    reflection, _index, path = reading_of(source, files: { "lib/catalog_setup.rb" => lookup })
    processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)

    evidence = reflection.dependency_evidence \
      [ processed_source.ast.children.last ], source: processed_source, names: [ "Workbook::Item" ]

    assert_equal :reflection, evidence
  end

  test "dependency_evidence distinguishes Kernel load from an unrelated load method" do
    files = { "lib/catalog_setup.rb" => "Workbook.const_get(:Item, false)\n" }
    examples = {
      "load File.join(__dir__, 'catalog_setup.rb')" => :unresolved_load,
      "::Kernel.public_send(:load, 'catalog_setup.rb')" => :unresolved_load,
      "relation.load" => :known
    }

    examples.each do |call, expected|
      source = "class Catalog; #{call}; end\n"
      reflection, _index, path = reading_of(source, files:)
      processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)
      known = reflection.dependency_evidence \
        [ processed_source.ast ], source: processed_source, names: [ "Workbook::Item" ]

      assert_equal expected, known, call
    end
  end

  test "dependency_evidence follows constants that may autoload file effects" do
    source = <<~RUBY
      module Workbook
        autoload :Setup, setup_path
        def self.read_settings = Setup
      end

      class Catalog
        LOAD_SETTINGS
      end
    RUBY
    files = { "lib/workbook_setup.rb" => "Workbook.const_get(:Item, false)\n" }
    examples = {
      "Workbook::Setup" => :unresolved_load,
      "Workbook.read_settings" => :unresolved_load,
      "Workbook::OtherSetup" => :known
    }

    examples.each do |expression, expected|
      code = source.sub("LOAD_SETTINGS", expression)
      reflection, _index, path = reading_of(code, files:)
      parsed = RuboCop::ProcessedSource.new(code, RUBY_VERSION.to_f, path)
      known = reflection.dependency_evidence([ parsed.ast.children.last ], source: parsed, names: [ "Workbook::Item" ])

      assert_equal expected, known, expression
    end
  end

  test "dependency_evidence keeps an unreadable or invalidated load unresolved" do
    source = "class Catalog; require_relative 'catalog_setup'; end\n"
    files = {
      "lib/catalog_setup.rb" => "# No setup yet.\n",
      "lib/unrelated.rb" => "module Workbook; class Item; end; end\nWorkbook.const_get(:Item, false)\n"
    }

    [ nil, "class " ].each do |replacement|
      reflection, index, path = reading_of(source, files:)
      processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)

      assert_not reflection.class_uses_known?(index["Workbook::Item"])

      file = project.path_of("lib/catalog_setup.rb")
      replacement ? File.write(file, replacement) : File.delete(file)

      evidence = reflection.dependency_evidence \
        [ processed_source.ast ], source: processed_source, names: [ "Workbook::Item" ]

      assert_equal :unresolved_load, evidence
    end
  end

  test "lookup_known? keeps track of which class gains an unknown ancestor" do
    reflection, index = reading_of(<<~RUBY)
      class Other::Child < get_parent; end
      module Outer
        include get_mixin
      end
    RUBY

    assert reflection.lookup_known?([ "Other::Target" ], scopes: [ index["Other"] ], first_components: [ "Target" ])
    assert_not reflection.lookup_known?([ "Outer::Target" ], scopes: [ index["Outer"] ], first_components: [ "Target" ])
    child = index["Other::Child"]

    assert_not reflection.lookup_known?([ "Other::Target" ], scopes: [ child ], first_components: [ "Target" ])
    assert_not reflection.lookup_known?([ "Outer::Target" ], scopes: [ nil ], first_components: [ "Target" ])
    assert reflection.lookup_known?([ "Other::Target" ], scopes: [], first_components: [ "Other" ])
  end

  test "lookup_known? attributes a mixin hook to its destination rather than its receiver" do
    reflection, index = reading_of("Other.send(:prepend_features, Outer)")

    assert reflection.lookup_known?([ "Other::Target" ], scopes: [ index["Other"] ], first_components: [ "Target" ])
    assert_not reflection.lookup_known?([ "Outer::Target" ], scopes: [ index["Outer"] ], first_components: [ "Target" ])
  end

  test "bindings_known? matches reflective writes by namespace and constant name" do
    reflection, = reading_of(<<~RUBY)
      module Other
        const_set(:Target, replacement)
        send(:remove_const, :Retired)
      end
    RUBY

    assert reflection.bindings_known?([ "Outer::Target", "Other::Untouched" ])
    assert_not reflection.bindings_known?([ "Other::Target" ])
    assert_not reflection.bindings_known?([ "Other::Retired::Item" ])
  end

  test "bindings_known? treats aliases of constant writers as possible mutations" do
    names = [ "Outer::Target" ]
    sources = {
      "class << Outer; alias change const_set; end" => false,
      "Outer.singleton_class.alias_method :forget, :remove_const" => false,
      "Outer.singleton_class.send(:alias_method, :defer, :autoload)" => false,
      "class << Outer; alias change_scope class_eval; end" => false,
      "Outer.singleton_class.alias_method :change, selected" => false,
      "class << Outer; alias order sort; end" => true,
      "alias $first $second" => true
    }

    sources.each do |source, expected|
      reflection, = reading_of(source)

      assert_equal expected, reflection.bindings_known?(names), source
    end
  end

  test "bindings_known? excludes known writes only inside the specified source ranges" do
    source = "Other.const_set(:Target, replacement)\nOuter.const_set(:Target, replacement)"
    reflection, index, path = reading_of(source)
    parsed = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)
    trusted = RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(parsed.ast.children.first.source_range)

    assert reflection.bindings_known?([ "Other::Target" ], except: [ trusted ])
    assert_not reflection.bindings_known?([ "Outer::Target" ], except: [ trusted ])

    File.unlink(path)
    without_source = RuboCop::Callbacksystems::ProjectIndex::Reflection.new(index)

    assert_not without_source.bindings_known?([ "Other::Target" ], except: [ trusted ])
  end

  test "bindings_known? retains unknown writes at the root and exact dynamic names below it" do
    reflection, = reading_of("namespace::Target = replacement\n")

    assert reflection.bindings_known?([ "Outer::Other" ])
    assert_not reflection.bindings_known?([ "Outer::Target" ])

    reflection, = reading_of("Object.const_set(dynamic_name, replacement)\n")

    assert_not reflection.bindings_known?([ "Outer::Target" ])
  end

  test "bindings_known? resolves a local alias on the left hand side of a constant assignment" do
    reflection, = reading_of("namespace = Other; namespace::Target = replacement\n")

    assert reflection.bindings_known?([ "Outer::Target" ])
    assert_not reflection.bindings_known?([ "Other::Target" ])
  end

  test "bindings_known? scopes top-level autoload and treats self inside a method as uncertain" do
    reflection, = reading_of("autoload :Outer, 'outer'\n")

    assert reflection.bindings_known?([ "Other::Target" ])
    assert_not reflection.bindings_known?([ "Outer::Target" ])

    reflection, = reading_of("def install; const_set(:Target, replacement); end\n")

    assert_not reflection.bindings_known?([ "Outer::Target" ])
  end

  test "bindings_known? reads constant writes in an evaluation block" do
    reflection, = reading_of("Other.class_eval { const_set(:Target, replacement) }\n")

    assert_not reflection.bindings_known?([ "Other::Target" ])
  end

  test "bindings_known? distinguishes a plain evaluation block from opaque code" do
    reflection, index = reading_of("Other.class_eval { def self.work; end }\n")

    assert reflection.bindings_known?([ "Other" ])
    assert reflection.class_uses_known?(index["Outer::Target"])
    assert_not reflection.class_uses_known?(index["Other::Target"])

    reflection, = reading_of("Other.class_eval(code)\n")

    assert_not reflection.bindings_known?([ "Outer::Target" ])
  end

  test "bindings_known? rules out interpolated selectors that cannot name a reflective operation" do
    reflection, = reading_of(%q[form.public_send("#{name}=", value)])

    assert reflection.bindings_known?([ "Outer::Target" ])

    reflection, = reading_of(%q[form.public_send("const_#{name}", selector, value)])

    assert_not reflection.bindings_known?([ "Outer::Target" ])
  end

  test "bindings_known? bounds partially dynamic constant writes by their receiver and name" do
    reflection, index = reading_of(%q[Other.public_send("const_#{operation}", :Target, false)])

    assert reflection.bindings_known?([ "Outer::Target" ])
    assert_not reflection.bindings_known?([ "Other::Target" ])
    assert_not reflection.class_uses_known?(index["Other::Target"])
    assert reflection.class_uses_known?(index["Outer::Target"])
  end

  test "bindings_known? follows the current in-memory index revision" do
    source = "Object.const_get(:Example)\n"
    reflection, index, path = reading_of(source)
    processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path)
    corrected = "Outer.const_set(:Target, replacement)\n"

    assert reflection.bindings_known?([ "Outer::Target" ])
    assert RuboCop::Callbacksystems::ProjectIndex::Freshness.update(index, processed_source, corrected)
    assert_not RuboCop::Callbacksystems::ProjectIndex::Reflection.for(index).bindings_known?([ "Outer::Target" ])
  end

  test "singleton_ancestry_known? scopes extensions to the class receiving them" do
    reflection, = reading_of("Outer.method(:extend).call(Hooks)")

    assert_not reflection.singleton_ancestry_known?(Set["Outer"])
    assert reflection.singleton_ancestry_known?(Set["Other"])
    assert reflection.bindings_known?([ "Other::Target" ])
  end

  test "singleton_ancestry_known? tracks low-level hooks on singleton and unknown destinations" do
    reflection, = reading_of("Other.send(:append_features, Outer.singleton_class)")

    assert_not reflection.singleton_ancestry_known?(Set["Outer"])
    assert reflection.singleton_ancestry_known?(Set["Other"])

    unknown, = reading_of("Other.send(:append_features, target)")

    assert_not unknown.singleton_ancestry_known?(Set["Outer"])
  end

  test "singleton_ancestry_known? tracks a direct extension on a constant receiver" do
    reflection, = reading_of("Other.extend(Hooks)")

    assert_not reflection.singleton_ancestry_known?(Set["Other"])
    assert reflection.singleton_ancestry_known?(Set["Outer"])
  end

  test "singleton_ancestry_known? can disregard deferred extensions with unknown receivers" do
    unknown, = reading_of(<<~RUBY)
      def decorate(destination, mixin)
        destination.public_send(:extend, mixin)
      end
    RUBY
    assert_not unknown.singleton_ancestry_known?(Set["Outer"])
    assert unknown.singleton_ancestry_known?(Set["Outer"], include_deferred_unbound: false)

    known, = reading_of(<<~RUBY)
      def decorate
        Outer.public_send(:extend, Hooks)
      end
    RUBY
    assert_not known.singleton_ancestry_known?(Set["Outer"], include_deferred_unbound: false)

    immediate, = reading_of("destination.public_send(:extend, Hooks)")

    assert_not immediate.singleton_ancestry_known?(Set["Outer"], include_deferred_unbound: false)
  end

  test "singleton_ancestry_known? attributes a partial extend selector to the receiving class" do
    reflection, = reading_of(<<~'RUBY')
      Other.public_send("ext#{suffix}end", Hooks)
    RUBY

    assert_not reflection.singleton_ancestry_known?(Set["Other"])
    assert reflection.singleton_ancestry_known?(Set["Outer"])
  end

  test "singleton_ancestry_known? requires a possible mixin argument for a partial selector" do
    reflection, = reading_of(<<~'RUBY')
      Other.public_send("ext#{suffix}end")
    RUBY

    assert reflection.singleton_ancestry_known?(Set["Other"])
  end

  test "singleton_ancestry_known? does not confuse a top-level include with a singleton mixin" do
    reflection, = reading_of("include Comparable")

    assert reflection.singleton_ancestry_known?(Set["Outer"])
  end

  test "singleton_ancestry_known? records reflective mixins on singleton classes" do
    reflection, = reading_of(<<~RUBY)
      class << Outer
        public_send(:prepend, Hooks)
      end
      ::Other.public_send(:singleton_class).include(Hooks)
    RUBY

    assert_not reflection.singleton_ancestry_known?(Set["Outer"])
    assert_not reflection.singleton_ancestry_known?(Set["Other"])
    assert reflection.singleton_ancestry_known?(Set["Unrelated"])
  end

  test "singleton_ancestry_known? leaves direct mixins on a resolved singleton to the index" do
    reflection, = reading_of(<<~RUBY)
      module Hooks; end

      class << Outer
        include Hooks
      end
    RUBY

    assert reflection.singleton_ancestry_known?(Set["Outer"])
  end

  test "singleton_ancestry_known? leaves a direct mixin on self in a singleton declaration to the index" do
    reflection, = reading_of(<<~RUBY)
      module Hooks; end

      module Outer
        class << self
          prepend Hooks
        end
      end
    RUBY

    assert reflection.singleton_ancestry_known?(Set["Outer"])
  end

  test "singleton_ancestry_known? keeps a mixin on a computed singleton receiver" do
    reflection, = reading_of(<<~RUBY)
      module Hooks; end

      class << Outer.itself
        prepend Hooks
      end
    RUBY

    assert_not reflection.singleton_ancestry_known?(Set["Outer"])
  end

  test "instance_ancestry_known? tracks unknown ancestors on the affected class" do
    reflection, index = reading_of(<<~RUBY)
      class Catalog
        prepend extensions
      end

      class Unrelated
      end
    RUBY

    assert_not reflection.instance_ancestry_known?([ index["Catalog"] ])
    assert reflection.instance_ancestry_known?([ index["Unrelated"] ])
  end

  private
    def reading_of(source, files: {})
      flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?
      sources = { "lib/models.rb" => MODELS, "lib/reflection.rb" => source }.merge(files)
      index = RuboCop::ProjectIndexLoader.build_index(sources.map { |file, contents| create_file(file, contents) })

      [ RuboCop::Callbacksystems::ProjectIndex::Reflection.for(index), index, project.path_of("lib/reflection.rb") ]
    end
end

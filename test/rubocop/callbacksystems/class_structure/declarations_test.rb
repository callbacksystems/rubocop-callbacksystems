require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::DeclarationsTest < HelpersTestCase
  include TemporaryProject

  test "local_definitions includes nested classes and modules reachable as direct declarations" do
    root = processed_source(<<~RUBY).ast
      module Admin
        class Item; end
        if enabled?
          class Conditional; end
        end
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)

    assert_equal %i[ Admin Item ], declarations.local_definitions.map { it.identifier.short_name }
  end

  test "namespace_declared_in_source_directory? recognizes local and indexed namespaces" do
    declarations = indexed_declarations("module Billing; end; Name = 'not a namespace'", local: "class Order; end")

    assert declarations.namespace_declared_in_source_directory?("Order")
    assert declarations.namespace_declared_in_source_directory?("Billing")
    assert_not declarations.namespace_declared_in_source_directory?("Name")
  end

  test "constant_declared? recognizes local and indexed namespaces and value bindings" do
    declarations = indexed_declarations(<<~INDEXED, local: <<~LOCAL)
      module Archive
        Limit = 2
      end
    INDEXED
      module Account
        Cache = {}
        class Profile; end
        ::Limit = 1
        dynamic_scope::Missing = 3
      end
    LOCAL

    declared = %w[ Account::Profile Account::Cache Archive::Limit Limit ]

    assert_equal declared, declared.select { declarations.constant_declared?(it) }
    assert_not declarations.constant_declared?("Account::Limit")
    assert_not declarations.constant_declared?("Account::Missing")
  end

  test "active_record_class_of finds an indexed model declared after a multibyte string" do
    declarations = indexed_declarations('"é"; class Order < ApplicationRecord; end; class Report; end')

    assert_same declarations.local_definitions.first, declarations.active_record_class_of(processed_source("Order").ast)
    assert_nil declarations.active_record_class_of(processed_source("Report").ast)
  end

  test "active_record_hierarchy_of follows factory assignments and named subclasses across files" do
    factories = create_file "lib/factories.rb", <<~RUBY
      "é"; MigrationOrder = Class.new(ActiveRecord::Base) do
        has_many :lines
      end
      ArchivedOrder = ::Class.new(MigrationOrder)
      Report = Class.new(Object)
      EmptyReport = Class.new
    RUBY
    model = create_file "lib/recent_order.rb", "class RecentOrder < ArchivedOrder; end"
    flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?

    index = RuboCop::ProjectIndexLoader.build_index([ factories, model ])
    root = RuboCop::ProcessedSource.new(File.read(model), RUBY_VERSION.to_f, model).ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: index)
    ancestors = declarations.active_record_hierarchy_of(processed_source("RecentOrder").ast)

    assert_equal [ "ArchivedOrder", "MigrationOrder", "ActiveRecord::Base" ], ancestors.map { it.parent_class.source }
    assert_equal "has_many :lines", ancestors.last.body.source
    assert_empty declarations.active_record_hierarchy_of(processed_source("Report").ast)
    assert_empty declarations.active_record_hierarchy_of(processed_source("EmptyReport").ast)
  end

  test "active_record_hierarchy_of ignores ambiguous assignments and shadowed builders without an index" do
    root = processed_source(<<~RUBY).ast
      MigrationOrder = Class.new(ActiveRecord::Base)
      Duplicate = Class.new(ActiveRecord::Base)
      Duplicate = Class.new(Object)

      module Factory
        Class = CustomBuilder
        Report = Class.new(ActiveRecord::Base)
        RealReport = ::Class.new(ActiveRecord::Base)
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)

    assert declarations.active_record_class_of(processed_source("MigrationOrder").ast)
    assert declarations.active_record_class_of(processed_source("Factory::RealReport").ast)
    assert_nil declarations.active_record_class_of(processed_source("Duplicate").ast)
    assert_nil declarations.active_record_class_of(processed_source("Factory::Report").ast)
  end

  test "class_of finds a class and prefers the declaration that names its superclass" do
    root = processed_source("class Order < Record; end; class Order; end; module Accounting; end").ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    order, = declarations.local_definitions

    assert_same order, declarations.class_of(processed_source("Order").ast)
    assert_nil declarations.class_of(processed_source("Accounting").ast)
    assert_nil declarations.class_of(processed_source("Missing").ast)
  end

  test "definitions_of ignores built in declarations and aliases without a class body" do
    declarations = indexed_declarations("Account = Object; class Subclass < Account; end")

    assert_empty declarations.definitions_of(processed_source("Object").ast)
    assert_empty declarations.definitions_of(processed_source("Account").ast)
  end

  test "definition_of resolves a declaration in its lexical scope and leaves ambiguity alone" do
    root = processed_source(<<~RUBY).ast
      class Item; end
      class ::Rooted; end
      class factory::Other; end
      module Admin
        class Item; end
        class Reopened; end
        class Reopened; end
        def resolve = [ Item, ::Item, Rooted, Reopened, Missing, factory::Dynamic, nil ]
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    item, rooted, _other, _admin, nested_item = declarations.local_definitions
    references = root.each_node(:def).first.body.children

    assert_equal [ nested_item, item, rooted, nil, nil, nil, nil ], references.map { declarations.definition_of(it) }
  end

  test "definitions_named finds exact namespaces without matching an unqualified namesake" do
    declarations = indexed_declarations("module Admin; class Order; end; end; class Order; end")
    local = processed_source("class Local; end").ast
    local_declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(local, project_index: nil)

    assert_equal "Order", declarations.definitions_named("Order").sole.identifier.source
    assert_equal "Admin::Order", declarations.qualified_name_of(declarations.definitions_named("Admin::Order").sole)
    assert_empty declarations.definitions_named("Other::Order")
    assert_equal [ local ], local_declarations.definitions_named("Local")
  end

  test "indexed_definitions_of finds the class nodes for an indexed namespace" do
    declarations = indexed_declarations("class Account; end; class Account; end")
    namespace = declarations.indexed_declaration_of(processed_source("Account").ast)

    assert_equal declarations.local_definitions, declarations.indexed_definitions_of(namespace)
  end

  test "inherits_from? follows declared bases and rejects a shadowed application convention" do
    root = processed_source(<<~RUBY).ast
      class ApplicationJob; end
      class Queued < ApplicationJob; end
      class BaseJob < ActiveJob::Base; end
      class Worker < BaseJob; end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    _base, queued, _job, worker = declarations.local_definitions
    options = { framework: [ "ActiveJob::Base" ], convention: "ApplicationJob" }

    assert declarations.inherits_from?(worker, **options)
    assert_not declarations.inherits_from?(queued, **options)
    assert_not declarations.inherits_from?(nil, **options)
  end

  test "hierarchy_of returns declarations in order starting at the derived class" do
    root = processed_source("class Parent; end; class Child < Parent; end").ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    parent, child = declarations.local_definitions

    assert_equal [ child, parent ], declarations.hierarchy_of(child)
  end

  test "superclass_reference_of reads the same superclass through reopenings and rejects disagreement" do
    root = processed_source(<<~RUBY).ast
      class Base < Framework; end
      class Base; end
      class Base < Framework; end
      class Conflicting < First; end
      class Conflicting < Second; end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    original, reopened, repeated, conflicting = declarations.local_definitions

    assert_equal %w[ Framework Framework Framework ],
      [ original, reopened, repeated ].map { declarations.superclass_reference_of(it).source }
    assert_nil declarations.superclass_reference_of(conflicting)
  end

  test "resolved_name_of prefers the indexed name and falls back to local declarations" do
    source = <<~RUBY
      module Admin
        class Item; end
        def current = Item
      end
    RUBY
    local = RuboCop::Callbacksystems::ClassStructure::Declarations.new(processed_source(source).ast, project_index: nil)
    indexed = indexed_declarations(source)

    assert_equal "Admin::Item", local.resolved_name_of(method_body(source))
    assert_equal "Admin::Item", indexed.resolved_name_of(processed_source("Admin::Item").ast)
    assert_nil local.resolved_name_of(processed_source("Missing").ast)
  end

  test "indexed_declaration_of resolves a constant through the index and skips dynamic receivers" do
    declarations = indexed_declarations("class Account; end")

    assert_equal "Account", declarations.indexed_declaration_of(processed_source("Account").ast).name
    assert_nil declarations.indexed_declaration_of(processed_source("factory::Account").ast)
  end

  test "qualified_name_of joins lexical namespaces and respects an explicit root" do
    root = processed_source("module Billing; class Order; end; class ::Catalog::Order; end; end").ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)

    assert_equal %w[ Billing Billing::Order Catalog::Order ],
      declarations.local_definitions.map { declarations.qualified_name_of(it) }
  end

  test "namespace_name_of follows indexed aliases" do
    declarations = indexed_declarations("module Inventory; end; Catalog = Inventory")

    assert_equal "Inventory", declarations.namespace_name_of(processed_source("Catalog").ast)
  end

  test "namespace_name_of does not use a local declaration shadowed by a value" do
    source = <<~RUBY
      module Inventory; end
      module Store
        Inventory = registry
        def current = Inventory
      end
    RUBY
    local = RuboCop::Callbacksystems::ClassStructure::Declarations.new(processed_source(source).ast, project_index: nil)

    assert_equal "Inventory", local.namespace_name_of(processed_source("Inventory").ast)
    assert_nil local.namespace_name_of(method_body(source))
  end

  test "indexed_class_consumers_of reads instance including classes for an indexed module" do
    declarations = indexed_declarations <<~RUBY
      module Authentication; end
      class Account; include Authentication; end
      class Other; extend Authentication; end
    RUBY
    authentication, account, other = declarations.local_definitions

    assert_equal [ account ], declarations.indexed_class_consumers_of(authentication)
    assert_empty declarations.indexed_class_consumers_of(other)
  end

  test "indexed_class_consumers_of reads subclasses of an indexed class" do
    declarations = indexed_declarations <<~RUBY
      class Account; end
      class Team < Account; end
    RUBY
    account, team = declarations.local_definitions

    assert_equal [ team ], declarations.indexed_class_consumers_of(account)
  end

  test "indexed_definitions_complete? reads conditional declarations and ignores visibility metadata" do
    declarations = indexed_declarations <<~RUBY
      module Archive
        if enabled?
          class Entry; end
        end

        private_constant :Entry
      end
    RUBY
    namespace = declarations.indexed_declaration_of(processed_source("Archive::Entry").ast)

    assert declarations.indexed_definitions_complete?(namespace)
    assert_equal [ :Entry ], declarations.indexed_definitions_of(namespace).map { it.identifier.short_name }
  end

  test "singleton_method_definitions_of reads class methods from the owner, concerns and extensions" do
    root = processed_source(<<~RUBY).ast
      module Settings
        extend ActiveSupport::Concern

        class_methods do
          def prefix = "billing"
        end

        module ClassMethods
          def suffix = "audit"
        end

        def account = nil
      end

      module Extension
        def registry = nil
      end

      module Included
        def label = nil
      end

      module Prepended
        def account_number = nil
      end

      module Other
        def alternate = nil
      end

      class Invoice
        include Settings
        extend Extension

        class << self
          include Included
          prepend Prepended
        end

        class << Settings
          include Other
        end

        def self.default = nil
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    invoice = declarations.local_definitions.last

    assert_equal %i[ default prefix suffix account_number label registry ],
      declarations.singleton_method_definitions_of(invoice).map(&:method_name)
  end

  test "singleton_method_definition_of keeps the latest direct method when both loads are known" do
    source = processed_source(<<~RUBY)
      class Entry
        def self.snapshot = :original
      end
      class Entry
        def self.snapshot = :current
      end
      Entry.snapshot
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(source.ast, project_index: nil)
    owner = declarations.local_definitions.first
    call = source.ast.children.last

    assert_equal :current, declarations.singleton_method_definition_of(owner, name: :snapshot, at: call).body.value
    assert_nil declarations.singleton_method_definition_of(owner, name: :missing, at: call)
  end

  test "singleton_installation_of captures the definition visible when a literal alias is installed" do
    owner = processed_source(<<~RUBY).ast
      class Entry
        def self.snapshot = :original
        record_before
        class << self
          alias capture snapshot
          alias_method :register, :capture
          alias_method :external, ENV.fetch("SNAPSHOT_SOURCE")
        end
        def self.snapshot = :later
        singleton_class.alias_method :latest, :snapshot
        archive
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(owner, project_index: nil)
    before_installation, after_installation = owner.body.each_child_node(:send).reject { it.method?(:alias_method) }

    assert_nil declarations.singleton_installation_of(owner, name: :register, at: before_installation)
    assert_nil declarations.singleton_installation_of(owner, name: :external, at: after_installation).definition
    assert_equal :original, declarations.singleton_installation_of(owner, name: :register, at: after_installation)
      .definition.body.value
    assert_equal :later, declarations.singleton_installation_of(owner, name: :latest, at: after_installation)
      .definition.body.value
  end

  test "singleton_installation_of retains the alias site when its target was installed dynamically" do
    owner = processed_source(<<~RUBY).ast
      class Invoice
        class << self
          define_method(:snapshot) { :entry }
          alias capture snapshot
        end

        register
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(owner, project_index: nil)
    entry = declarations.singleton_installation_of(owner, name: :capture, at: owner.body.children.last)

    assert_nil entry.definition
    assert_equal "alias capture snapshot", entry.statement.source
  end

  test "singleton_installation_of locates a concern method only after the concern is included" do
    root = processed_source(<<~RUBY).ast
      module Configuration
        extend ActiveSupport::Concern
        class_methods do
          def register = true
        end
      end

      class SeparateOrder; end

      class Order
        DEFAULT = :standard
        SeparateOrder.class_eval { include Configuration }
        record_before
        include Configuration
        record_after
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    owner = root.children.last
    before, _, after = owner.body.each_child_node(:send).to_a
    entry = declarations.singleton_installation_of(owner, name: :register, at: after)

    assert_nil declarations.singleton_installation_of(owner, name: :register, at: before)
    assert_equal :register, entry.definition.method_name
    assert_equal "include Configuration", entry.statement.source
  end

  test "singleton_installation_of keeps a guarded ClassMethods definition as a candidate" do
    root = processed_source(<<~RUBY).ast
      module Configuration
        extend ActiveSupport::Concern

        module ClassMethods
          if enabled?
            def register = true
          end
        end
      end

      class Order
        include Configuration
        register
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    owner = root.children.last
    entry = declarations.singleton_installation_of(owner, name: :register, at: owner.body.children.last)

    assert_equal :register, entry.candidate.method_name
    assert_nil entry.definition
  end

  test "singleton_installation_of accounts for a higher priority prepend at the call site" do
    root = processed_source(<<~RUBY).ast
      module Workflow
        def register(name) = name
      end

      class Invoice
        class << self
          def dispatch(name) = :registered
          alias register dispatch
          alias record_event dispatch
        end

        register(:before)
        singleton_class.prepend(Workflow)
        register(:after)
        singleton_class.prepend(UnknownExtension)
        record_event(:last)
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    owner = root.children.last
    before, after = owner.body.each_child_node(:send).select { it.method?(:register) }
    last = owner.body.children.last

    before_installation = declarations.singleton_installation_of(owner, name: :register, at: before)

    assert_equal :dispatch, before_installation.definition.method_name
    assert_nil declarations.singleton_installation_of(owner, name: :register, at: after).definition
    assert_nil declarations.singleton_installation_of(owner, name: :record_event, at: last).definition
  end

  test "singleton_installation_of keeps concern lookups uncertain through dependencies or an opaque prepend" do
    root = processed_source(<<~RUBY).ast
      module Configuration
        extend ActiveSupport::Concern
        class_methods do
          def register = true
        end
      end

      module Wrapper
        extend ActiveSupport::Concern
        include Configuration
      end

      class ViaWrapper
        include Wrapper
        first
      end

      class Order
        include Configuration
        singleton_class.prepend(UnknownExtension)
        last
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    via_wrapper, owner = root.children.last(2)

    assert_nil declarations.singleton_installation_of(via_wrapper, name: :register, at: via_wrapper.body.children.last)
    assert_nil declarations.singleton_installation_of(owner, name: :register, at: owner.body.children.last)
  end

  test "singleton_installation_of retains evidence of an unresolved singleton extension" do
    root = processed_source(<<~RUBY).ast
      module Configuration
        def register = :configured
      end

      class Order
        extend Configuration
        register
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    owner = root.children.last
    installation = declarations.singleton_installation_of(owner, name: :register, at: owner.body.children.last)

    assert_nil installation.candidate
    assert_equal "def register = :configured", installation.statement.source
  end

  test "singleton_method_named? includes explicit singleton installation and methods from extensions" do
    root = processed_source(<<~RUBY).ast
      module Naming
        define_method(:table_name_suffix) { "_audit" }
        def prefix = "audit_"
        alias source_prefix prefix
      end

      class Invoice
        extend Naming
        define_method(:instance_only) {}
        alias instance_alias instance_only
        self.define_singleton_method(:table_name_prefix) { "billing_" }
        Other.define_singleton_method(:external_only) {}

        class << self
          alias_method :alternate_prefix, :prefix
        end
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    invoice = declarations.local_definitions.last

    %i[ prefix source_prefix table_name_prefix table_name_suffix alternate_prefix ].each do |name|
      assert declarations.singleton_method_named?(invoice, [ name ])
    end
    assert_not declarations.singleton_method_named?(invoice, [ :prefix ]) { it.method?(:prefix) }
    assert_not declarations.singleton_method_named?(invoice, [ :instance_only ])
    assert_not declarations.singleton_method_named?(invoice, [ :instance_alias ])
    assert_not declarations.singleton_method_named?(invoice, [ :external_only ])
  end

  test "singleton_method_named? includes guarded methods that can be installed on a concern's consumers" do
    root = processed_source(<<~RUBY).ast
      module Naming
        extend ActiveSupport::Concern

        class_methods do
          if custom_names?
            def table_name_prefix = "audit_"
            define_method(:table_name_suffix) { "_events" }
          end

          Other.instance_eval { def decorate = true }
          def unreachable = true if false
        end
      end

      class Invoice
        include Naming
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    owner = root.children.last

    assert declarations.singleton_method_named?(owner, [ :table_name_prefix ])
    assert declarations.singleton_method_named?(owner, [ :table_name_suffix ])
    assert_not declarations.singleton_method_named?(owner, [ :decorate ])
    assert_not declarations.singleton_method_named?(owner, [ :unreachable ])
  end

  test "singleton_method_customized? finds external installations on the named owner" do
    ast = processed_source(<<~RUBY).ast
      class Orders; end
      class Invoices; end
      def Orders.class_eval(&operation) = operation.call
      Invoices.define_singleton_method(:instance_eval) { |&operation| operation.call }
    RUBY
    orders, invoices, = ast.children
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)

    assert declarations.singleton_method_customized?(:class_eval, owner: orders)
    assert declarations.singleton_method_customized?(:instance_eval, owner: invoices)
    assert_not declarations.singleton_method_customized?(:class_eval, owner: invoices)
  end

  test "singleton_method_customized? checks named receivers and alternative selectors" do
    root = processed_source(<<~RUBY).ast
      class Registry
        def self.register = observe
      end

      def Registry.compile = observe

      class << Module
        def new(...) = super
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)

    assert declarations.singleton_method_customized?(:register, receiver: "Registry")
    assert declarations.singleton_method_customized?(:build, :compile, receiver: "Registry")
    assert declarations.singleton_method_customized?(:new, receiver: "Module")
    assert_not declarations.singleton_method_customized?(:build, :autoload, receiver: "Registry")
  end

  test "concerns_of finds nested instance mixins that extend ActiveSupport::Concern" do
    root = processed_source(<<~RUBY).ast
      module Logging
        extend ActiveSupport::Concern
      end

      module Formatting
        include Logging
      end

      class Invoices
        include Formatting
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    logging, _formatting, invoices = declarations.local_definitions

    assert_equal [ logging ], declarations.concerns_of(invoices)
  end

  test "concern_applications_of finds guarded class methods without claiming an exact inclusion" do
    root = processed_source(<<~RUBY).ast
      module Tracking
        extend ActiveSupport::Concern

        class_methods do
          def method_added(name) = track(name)
        end
      end

      class Order
        include Tracking if enabled?
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    owner = root.children.last

    assert declarations.singleton_method_named?(owner, [ :method_added ])
    assert_empty declarations.included_modules_of(owner)
    assert_equal [ root.children.first ], declarations.concern_applications_of(owner).included_mixins
  end

  test "instance_owners_of follows nested mixins and visits each declaration once" do
    root = processed_source(<<~RUBY).ast
      module Auditable; end
      module Traceable
        include Auditable
      end
      class Order
        prepend Traceable
        include Auditable
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    auditable, traceable, order = declarations.local_definitions

    assert_equal Set[order, auditable, traceable], declarations.instance_owners_of([ order ]).to_a.to_set
  end

  test "fragments_of finds the reopenings of the same indexed class" do
    declarations = indexed_declarations <<~RUBY
      class Account; end
      class Account; end
      class Organization; end
    RUBY
    account, reopening, organization = declarations.local_definitions

    assert_equal [ account, reopening ], declarations.fragments_of(account)
    assert_equal [ organization ], declarations.fragments_of(organization)
  end

  test "included_modules_of resolves direct include and prepend without following extend or conditionals" do
    root = processed_source(<<~RUBY).ast
      class Order
        module Readable; end
        module Cached; end
        module Extended; end
        module Conditional; end
        class Unrelated; end
        self.include Order::Readable, Unrelated
        prepend Cached
        extend Extended
        include Conditional if enabled?
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    order, readable, cached = declarations.local_definitions

    assert_equal [ readable, cached ], declarations.included_modules_of(order)
  end

  test "instance_mixins_in preserves each macro and the order of its resolved arguments" do
    root = processed_source(<<~RUBY).ast
      module Alpha; end
      module Beta; end
      class Owner
        include Alpha, Beta
        prepend Beta
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    alpha, beta, owner = declarations.local_definitions

    assert_equal [ [ :include, [ alpha, beta ] ], [ :prepend, [ beta ] ] ], declarations.instance_mixins_in(owner.body)
  end

  test "mixins_of resolves each literal argument without following non-modules" do
    root = processed_source("module Visible; end; class Data; end; include Visible, Data, unknown").ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)

    invocation = Helpers.instance_mixin_invocation_of(root.children.last)

    assert_equal [ root.children.first ], declarations.mixins_of(invocation)
  end

  test "precedes? compares the source order of statements in one file" do
    source = processed_source("prepare; publish")
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(source.ast, project_index: nil)
    first, last = source.ast.children

    assert declarations.precedes?(first, later: last)
    assert_not declarations.precedes?(last, later: first)
  end

  test "relative_loads reads the project snapshot only when an index is available" do
    declarations = indexed_declarations("class Account; end")
    local = RuboCop::Callbacksystems::ClassStructure::Declarations.new(nil, project_index: nil)

    assert_instance_of RuboCop::Callbacksystems::ProjectIndex::RelativeLoads, declarations.relative_loads
    assert_nil local.relative_loads
  end

  private
    def indexed_declarations(source, local: source)
      path = create_file("lib/example.rb", source)
      flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?

      project_index = RuboCop::ProjectIndexLoader.build_index([ path ]) || flunk("Expected a project index")
      root = RuboCop::AST::ProcessedSource.new(local, RUBY_VERSION.to_f, path).ast

      RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index:)
    end
end

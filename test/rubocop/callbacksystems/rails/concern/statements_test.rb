require "test_helper"

class RuboCop::Callbacksystems::Rails::Concern::StatementsTest < HelpersTestCase
  test "mixins_for includes both direct and replayed mixins" do
    root = processed_source(<<~RUBY).ast
      module Audit; end
      module Logging
        extend ActiveSupport::Concern
        included { include Audit }
      end
      class Controller
        include Logging
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    owner = declarations.local_definitions.last

    assert_equal %i[ Logging Audit ], RuboCop::Callbacksystems::Rails::Concern::Statements
      .mixins_for(owner, declarations:).map { it.identifier.short_name }
  end

  test "to_a follows dependency order and invokes each concern once with the applied hook" do
    root = processed_source(<<~RUBY).ast
      module First
        extend ActiveSupport::Concern
        included do
          before_action :first
        end
      end

      module Second
        extend ActiveSupport::Concern
        prepended do
          before_action :second
        end
      end

      module Wrapper
        extend ActiveSupport::Concern
        prepend Second
        include First

        included do
          before_action :included_wrapper
        end

        prepended do
          before_action :prepended_wrapper
        end
      end

      module Plain; end
      class Base
        before_action :base
        include First
      end
      class Child < Base
        prepend Wrapper, Plain
        include First
        before_action :child
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    statements = RuboCop::Callbacksystems::Rails::Concern::Statements
      .new(declarations.local_definitions.last(2), declarations:)

    assert_equal %i[ base first second prepended_wrapper child ], statements.to_a.map { it.first_argument.value }
  end

  test "entries preserves the site of each replayed statement" do
    root = processed_source <<~RUBY
      module Audits
        extend ActiveSupport::Concern
        included { before_action :audit }
      end
      class Consumer
        include Audits
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root.ast, project_index: nil)
    consumer = declarations.local_definitions.last
    statements = RuboCop::Callbacksystems::Rails::Concern::Statements.new([ consumer ], declarations:)
    entry = statements.entries.first

    assert_equal :before_action, entry.statement.method_name
    assert_same consumer.body, entry.site.statement
  end

  test "hook_statements returns possible concern code without changing ordered replay" do
    root = processed_source(<<~RUBY).ast
      module Audits
        extend ActiveSupport::Concern
        included { before_action :audit }
        prepended { before_action :prepare_audit }
      end
      module Foreign
        extend ActiveSupport::Concern
        included { before_action :unrelated }
      end
      class Consumer
        include Audits if active?
        prepend Audits unless active?
        include Foreign if false
        Other.instance_eval { include Foreign }
        before_action :authenticate
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    owners = [ root.children.last ]
    statements = RuboCop::Callbacksystems::Rails::Concern::Statements.new(owners, declarations:)
    applications = RuboCop::Callbacksystems::Rails::Concern::Statements::Applications.new(owners, declarations:)

    assert_equal %i[ audit prepare_audit ], applications.hook_statements.map { it.first_argument.value }
    assert_empty statements.included_mixins
  end

  test "hook_statements expands guarded inclusions inside a replayed concern hook" do
    root = processed_source(<<~RUBY).ast
      module Audits
        extend ActiveSupport::Concern
        included { before_action :audit }
        prepended { before_action :prepare_audit }
      end
      module Wrapper
        extend ActiveSupport::Concern
        included do
          if active?
            include Audits
          else
            prepend Audits
          end
        end
      end
      class Consumer
        include Wrapper
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    owners = [ root.children.last ]
    applications = RuboCop::Callbacksystems::Rails::Concern::Statements::Applications.new(owners, declarations:)
    exact_replay = RuboCop::Callbacksystems::Rails::Concern::Statements.new(owners, declarations:)

    assert_equal %i[ audit prepare_audit ],
      applications.hook_statements.select(&:call_type?).map { it.first_argument.value }
    assert_equal [ :Wrapper ], exact_replay.included_mixins.map { it.identifier.short_name }
  end

  test "included_mixins tracks a nested inclusion and the site that installs its hook" do
    root = processed_source(<<~RUBY).ast
      module Inner
        extend ActiveSupport::Concern
        included { validate :check }
      end

      module Outer
        extend ActiveSupport::Concern
        included { include Inner }
      end

      class Form
        include Outer
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    form = declarations.local_definitions.last
    statements = RuboCop::Callbacksystems::Rails::Concern::Statements.new([ form ], declarations:)

    assert_equal %i[ Outer Inner ], statements.included_mixins.map { it.identifier.short_name }
    assert_same form.body, statements.site_of(statements.to_a.first).statement
  end

  test "site_of retains the mixins attached when a dependency hook runs" do
    root = processed_source(<<~RUBY).ast
      module First
        extend ActiveSupport::Concern
        included do
          with_options allow_nil: true do |options|
            options.validates :name, presence: true
          end
        end
      end
      module Wrapper
        extend ActiveSupport::Concern
        include First
      end
      module Later; end
      class Consumer
        include Later, Wrapper
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    consumer = declarations.local_definitions.last
    statements = RuboCop::Callbacksystems::Rails::Concern::Statements.new([ consumer ], declarations:)
    site = statements.site_of(statements.to_a.first.body)

    assert_same consumer.body, site.statement
    assert_equal [ :First ], site.mixins.map { it.identifier.short_name }
    assert_nil statements.site_of(root)
  end
end

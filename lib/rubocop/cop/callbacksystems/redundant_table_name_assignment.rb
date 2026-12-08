# A model whose table already follows inflection does not need to repeat its table name.
#
# @example
#   # bad
#   class Order < ApplicationRecord
#     self.table_name = "orders"
#   end
#
#   # good
#   class Order < ApplicationRecord
#   end
class RuboCop::Cop::Callbacksystems::RedundantTableNameAssignment < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  MESSAGE = "Rails infers this table name with standard inflections. Remove the assignment if your inflections agree."

  def external_dependency_checksum
    [ super, configuration(ruby_version: config.target_ruby_version).checksum ].join(":")
  end

  def on_new_investigation
    super
    @table_naming = nil
  end

  def on_class(node)
    if top_level_model?(node)
      report TableName.new(node, declarations:) { customized_naming_for?(it) }
    end
  end

  private
    def configuration(ruby_version: processed_source.ruby_version)
      configurations[ruby_version] ||= RuboCop::Callbacksystems::Rails::TableNaming::Configuration.new \
        project_root, ruby_version:
    end

    def configurations
      @configurations ||= {}
    end

    def customized_naming_for?(owners)
      configuration.uncertain? || inflections_customized? ||
        (table_naming.receivers | configuration.receivers).intersect?(owners)
        || (table_naming.concrete_receivers | configuration.concrete_receivers).intersect?(owners.drop(1))
    end

    def inflections_customized?
      table_naming.inflections_customized? || configuration.inflections_customized?
    end

    def table_naming
      @table_naming ||= RuboCop::Callbacksystems::Rails::TableNaming.new \
        processed_source.ast, project_index: source_project_index, ruby_version: processed_source.ruby_version
    end

    class TableName
      include RuboCop::Callbacksystems::Helpers
      include RuboCop::Callbacksystems::Rails::ClassNames

      def initialize(model, declarations:, &customized_naming)
        @model = model
        @declarations = declarations
        @customized_naming = customized_naming
        @class_bodies = {}.compare_by_identity
      end

      def offense
        RuboCop::Callbacksystems::Offense.new(assignments.first, MESSAGE) if redundant_assignment?
      end

      private
        attr_reader :model, :declarations, :class_bodies, :customized_naming

        def redundant_assignment?
          assignments.one? && own_table? && conventional_name? && !abstract_model?
        end

        def assignments
          @assignments ||= statements_in(model.body).select { table_name_assignment?(it) }
        end

        def table_name_assignment?(node)
          node.send_type? && node.receiver&.self_type? &&
            node.method?(RuboCop::Callbacksystems::Rails::TableNaming::TABLE_NAME_WRITER)
        end

        def own_table?
          if framework_base?
            application_hierarchy.drop(1).all? { abstract_parent?(it) }
          else
            conventional_unresolved_base?
          end
        end

        def framework_base?
          framework_constant? \
            declarations.superclass_reference_of(application_hierarchy.last), named: ACTIVE_RECORD_BASE, declarations:
        end

        def application_hierarchy
          @application_hierarchy ||= declarations.hierarchy_of(model)
            .take_while { declarations.qualified_name_of(it) != ACTIVE_RECORD_BASE }
        end

        def abstract_parent?(parent)
          body = class_body_of(parent)
          markers = abstract_declarations_in(body)
          markers.all? { makes_abstract?(it.invocation) } && body.to_a.any? do |statement|
            markers.any? { it.node.equal?(statement) } && before_model?(body.site_of(statement).statement)
          end
        end

        def class_body_of(owner)
          class_bodies[owner] ||= ClassBody.new(owner, declarations:)
        end

        def abstract_declarations_in(body)
          body.calls.select { abstract_declaration?(it.invocation) }
        end

        def abstract_declaration?(invocation)
          invocation.method?(RuboCop::Callbacksystems::Rails::TableNaming::ABSTRACT_CLASS_MACRO) ||
            RuboCop::Callbacksystems::Rails::TableNaming.abstract_class_write?(invocation)
        end

        def makes_abstract?(invocation)
          invocation.method?(RuboCop::Callbacksystems::Rails::TableNaming::ABSTRACT_CLASS_MACRO) ||
            invocation.first_argument.true_type?
        end

        def before_model?(statement)
          location = statement.source_range
          model_location = model.source_range
          if location.source_buffer.equal?(model_location.source_buffer)
            location.begin_pos < model_location.begin_pos
          else
            order = declarations.relative_loads&.precedes?(statement, later: model)
            order.nil? ? initially_declared?(statement) : order
          end
        end

        def initially_declared?(statement)
          owner = enclosing_class_or_module_of(statement)
          fragments = declarations.fragments_of(owner).select(&:parent_class)
          fragments.one? && owner.equal?(fragments.first)
        end

        def conventional_unresolved_base?
          reference = declarations.superclass_reference_of(model)
          application_hierarchy.one? && unrooted_constant_name_of(reference) == APPLICATION_RECORD &&
            declarations.resolved_name_of(reference).nil?
        end

        def conventional_name?
          redundant_name? && standard_naming?
        end

        def redundant_name?
          value = assignments.first.first_argument
          value.str_type? && value.value == model.identifier.short_name.to_s.tableize
        end

        def standard_naming?
          !customized_naming.call(naming_owners) &&
            application_hierarchy.none? { custom_naming?(it) }
        end

        def naming_owners
          @naming_owners ||= begin
            parent = declarations.superclass_reference_of(model)
            owners = application_hierarchy.map { declarations.qualified_name_of(it) }
            owners + [ declarations.resolved_name_of(parent) || unrooted_constant_name_of(parent), ACTIVE_RECORD_BASE ]
          end
        end

        def custom_naming?(owner)
          class_body_of(owner).calls.any? { naming_setting?(it) } ||
            declarations.singleton_method_named?(owner, naming_methods_in(owner))
        end

        def naming_setting?(call)
          call.invocation.method?(*RuboCop::Callbacksystems::Rails::TableNaming::SETTINGS) ||
            (call.invocation.method?(RuboCop::Callbacksystems::Rails::TableNaming::TABLE_NAME_WRITER) &&
              assignments.none? { it.equal?(call.node) })
        end

        def naming_methods_in(owner)
          if owner.equal?(model)
            RuboCop::Callbacksystems::Rails::TableNaming::NAMING_METHODS
          else
            RuboCop::Callbacksystems::Rails::TableNaming::INHERITED_NAMING_METHODS
          end
        end

        def abstract_model?
          abstract_declarations_in(class_body_of(model)).any? do |call|
            !call.invocation.first_argument&.falsey_literal?
          end
        end

        class ClassBody
          include RuboCop::Callbacksystems::Helpers

          Call = Data.define(:node, :invocation)

          delegate :to_a, :site_of, to: :statements

          def initialize(owner, declarations:)
            @owner = owner
            @declarations = declarations
          end

          def calls
            @calls ||= statements.to_a.flat_map { calls_in(it) }
          end

          private
            attr_reader :owner, :declarations

            def statements
              @statements ||= RuboCop::Callbacksystems::Rails::Concern::Statements.new \
                declarations.fragments_of(owner), declarations:
            end

            def calls_in(statement)
              execution = RuboCop::Callbacksystems::Execution::Immediate.new(statement, follow_conditions: true)
              execution.sends.filter_map do |node|
                invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
                Call.new(node, invocation) if targets_owner?(invocation, at: node, boundary: statement.parent)
              end
            end

            def targets_owner?(invocation, at:, boundary:)
              if invocation.on_self?
                self_preserved_between?(at, boundary:)
              else
                declarations.resolved_name_of(invocation.resolved_receiver) == declarations.qualified_name_of(owner)
              end
            end
        end
    end
end

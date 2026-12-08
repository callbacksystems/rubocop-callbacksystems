# A concern should add one capability to its host. A module that adds many methods is a candidate for an object that
# owns the work and its state.
#
# @example
#   # bad - a concern with eleven methods
#   module Report::Exportable
#     extend ActiveSupport::Concern
#     # eleven method definitions
#   end
#
#   # good - one entry point delegates the work to a domain object
#   module Report::Exportable
#     def export
#       Export.new(self).document
#     end
#   end
class RuboCop::Cop::Callbacksystems::ConcernMethodCount < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  MESSAGE = "This concern defines %<count>d methods. The limit is %<allowed_count>d. " \
    "Extract a cohesive operation into an object."

  def on_module(node)
    report Concern.new(node, allowed_count: cop_config.fetch("Count"), declarations:)
  end

  private
    class Concern
      include RuboCop::Callbacksystems::Helpers

      def initialize(node, allowed_count:, declarations:)
        @node = node
        @allowed_count = allowed_count
        @declarations = declarations
      end

      def offense
        if concern? && method_count > allowed_count
          RuboCop::Callbacksystems::Offense.new(node.identifier, format(MESSAGE, count: method_count, allowed_count:))
        end
      end

      private
        attr_reader :node, :allowed_count, :declarations

        def concern?
          concern_module?(node) || included_module?
        end

        def included_module?
          if owner&.class_type?
            declarations.included_modules_of(owner).any? { it.equal?(node) }
          end
        end

        def owner
          @owner ||= enclosing_class_or_module_of(node) || declarations.class_of(node.identifier.namespace)
        end

        def method_count
          @method_count ||= method_definitions_in(node.body) + class_sections.sum { method_definitions_in(it.body) }
        end

        def method_definitions_in(body)
          statements_in(body).sum { instance_method_definitions_in(it).size }
        end

        def class_sections
          concern_class_method_sections_in(node)
        end
    end
end

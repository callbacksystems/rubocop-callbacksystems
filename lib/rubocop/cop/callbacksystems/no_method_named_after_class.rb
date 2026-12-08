# A class name identifies what an object represents. Its public methods name
# the operations it performs and the values it returns. A predicate ending in
# `?` still repeats the class name when the rest of the name matches.
#
# @example
#   # bad
#   class Address
#     def address
#       lines.join(", ")
#     end
#   end
#
#   # good
#   class Address
#     def formatted
#       lines.join(", ")
#     end
#   end
#
class RuboCop::Cop::Callbacksystems::NoMethodNamedAfterClass < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  def on_def(node)
    report MethodName.new(node, declarations:)
  end

  private
    class MethodName
      include RuboCop::Callbacksystems::Helpers

      MESSAGE = "Public method `%<method>s` repeats the class name `%<class>s`. " \
        "Name the object for what it represents or the method for what it does."

      def initialize(node, declarations:)
        @node = node
        @declarations = declarations
      end

      def offense
        if repeats_class_name? && public_instance_method?
          RuboCop::Callbacksystems::Offense.new(node.loc.name, message)
        end
      end

      private
        attr_reader :node, :declarations

        def repeats_class_name?
          owner&.class_type? && node.method_name.to_s.delete_suffix("?") == class_name.underscore
        end

        def owner
          @owner ||= enclosing_class_or_module_of(node)
        end

        def class_name
          declared_name_of(owner).to_s
        end

        def public_instance_method?
          direct_instance_method?(node) && visibility.public?
        end

        def visibility
          RuboCop::Callbacksystems::ClassStructure::InstanceVisibility.new \
            node, lookup: RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new([ owner ], declarations:)
        end

        def message
          format(MESSAGE, method: node.method_name, class: class_name)
        end
    end
end

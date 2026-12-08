# When a class or module starts with the name of a namespace declared in the same scope and directory, use that
# namespace. The split must leave a valid constant name. Registered RuboCop cops and conventional test cases keep
# the names expected by their tooling.
#
# @example
#   # bad
#   class Order
#   end
#
#   class OrderLine
#   end
#
#   # good
#   class Order
#   end
#
#   class Order::Line
#   end
class RuboCop::Cop::Callbacksystems::PreferNamespaceOverPrefix < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  def on_class(node)
    report Declaration.new(node, declarations:, test_file: test_file?(processed_source.file_path))
  end

  alias on_module on_class

  private
    class Declaration
      include RuboCop::Callbacksystems::Helpers

      MESSAGE = "Use `%<replacement>s` for `%<name>s` because `%<prefix>s` is declared in the same directory."

      def initialize(node, declarations:, test_file:)
        @node = node
        @declarations = declarations
        @test_file = test_file
      end

      def offense
        if (prefix = existing_prefix)
          RuboCop::Callbacksystems::Offense.new(node.identifier, message_for(prefix))
        end
      end

      private
        attr_reader :node, :declarations, :test_file

        def existing_prefix
          if literal_declaration? && !conventional_identifier?
            prefixes.find do |prefix|
              declarations.namespace_declared_in_source_directory?(prefix) &&
                !declarations.constant_declared?(replacement_for(prefix))
            end
          end
        end

        def literal_declaration?
          constant_name_of(node.identifier).present?
        end

        def conventional_identifier?
          test_case_name? || registered_cop?
        end

        def test_case_name?
          test_file && node.class_type? && short_name.end_with?("Test")
        end

        def short_name
          node.identifier.short_name.to_s
        end

        def registered_cop?
          cop_declaration? && declarations.hierarchy_of(node).any? do |ancestor|
            unrooted_constant_name_of(declarations.superclass_reference_of(ancestor)) == "RuboCop::Cop::Base"
          end
        end

        def cop_declaration?
          node.class_type? && qualified_name.start_with?("RuboCop::Cop::")
        end

        def qualified_name
          @qualified_name ||= declarations.indexed_declaration_of(node.identifier)&.name ||
            declarations.qualified_name_of(node)
        end

        def prefixes
          (1...short_name.length).reverse_each.filter_map { prefix_at(it) }
        end

        def prefix_at(index)
          if short_name[index].match?(/\A[[:upper:]]/)
            name = short_name[...index]
            namespace, separator, = qualified_name.rpartition("::")
            name == namespace.demodulize ? namespace : "#{namespace}#{separator}#{name}"
          end
        end

        def replacement_for(prefix)
          "#{prefix}::#{short_name.delete_prefix(prefix.demodulize)}"
        end

        def message_for(prefix)
          format(MESSAGE, replacement: replacement_for(prefix), name: qualified_name, prefix: prefix)
        end
    end
end

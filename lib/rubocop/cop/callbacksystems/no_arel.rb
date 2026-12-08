# Keep database queries on Active Record's public query API. This includes using
# its filtering and ordering methods for predicates and ordering expressions.
#
# @example
#   # bad
#   Book.where(Book.arel_table[:published].eq(true)).order(Arel.sql("title"))
#
#   # bad
#   Book.where(published: true).arel
#
#   # good
#   Book.where(published: true).order(:title)
#
class RuboCop::Cop::Callbacksystems::NoArel < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis
  include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

  MESSAGE = "Use Active Record's public query API. Arel is prohibited."
  METHOD_LOOKUPS = RuboCop::Callbacksystems::Methods::Macros::BOUND_METHOD_LOOKUPS |
    RuboCop::Callbacksystems::Methods::Macros::UNBOUND_METHOD_LOOKUPS
  CONSTANTIZERS = %i[ constantize safe_constantize ]
  RESTRICT_ON_SEND = AREL_METHODS | METHOD_LOOKUPS | CONSTANTIZERS | %i[ alias_method const_get require to_proc ] |
    RuboCop::Callbacksystems::Methods::ReflectiveCall::REFLECTIVE_INVOCATIONS

  def on_const(node)
    if node.short_name.to_s == RuboCop::Callbacksystems::Rails::ClassNames::AREL
      report Reference.new(node, declarations:)
    end
  end

  def on_send(node)
    report Reference.new(node, declarations:)
  end

  alias on_csend on_send

  def on_block_pass(node)
    report_symbol_reference(node.children.first)
  end

  def on_alias(node)
    report_symbol_reference(node.children.last)
  end

  private
    def report_symbol_reference(name)
      add_offense(name, message: MESSAGE) if name&.sym_type? && AREL_METHODS.include?(name.value)
    end

    class Reference
      include RuboCop::Callbacksystems::Helpers
      include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

      def initialize(node, declarations:)
        @node = node
        @declarations = declarations
      end

      def offense
        reference = node.const_type? ? constant_reference : call_reference
        RuboCop::Callbacksystems::Offense.new(reference, MESSAGE) if reference
      end

      private
        attr_reader :node, :declarations

        def constant_reference
          if core_constant?(node)
            node if root_constant?(node, name: RuboCop::Callbacksystems::Rails::ClassNames::AREL)
          elsif root_constant?(node.namespace, name: "Object")
            node
          end
        end

        def root_constant?(constant, name:)
          framework_constant?(constant, named: name, declarations:)
        end

        def call_reference
          AREL_METHODS.include?(invocation.operation) ? invocation.operation_location : indirect_reference
        end

        def invocation
          @invocation ||= RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
        end

        def indirect_reference
          case invocation.operation
          when *METHOD_LOOKUPS then method_name_token(invocation.first_argument)
          when :alias_method then method_name_token(invocation.arguments.second)
          when :to_proc then method_name_token(node.receiver) if node.receiver&.sym_type?
          else namespace_reference
          end
        end

        def method_name_token(token)
          token if AREL_METHODS.include?(RuboCop::Callbacksystems::Methods::ReflectiveCall.selector_of(token))
        end

        def namespace_reference
          case invocation.operation
          when *CONSTANTIZERS then constant_name_token(invocation.resolved_receiver)
          when :const_get then constant_lookup
          when :require then library_token(invocation.first_argument) if kernel_require?
          end
        end

        def constant_name_token(token)
          if token&.type?(:sym, :str)
            root = token.value.to_s.delete_prefix("::").delete_prefix("Object::").split("::").first
            token if root == RuboCop::Callbacksystems::Rails::ClassNames::AREL
          end
        end

        def constant_lookup
          token = constant_name_token(invocation.first_argument)
          token if token && root_lookup?(token)
        end

        def root_lookup?(token)
          token.value.to_s.start_with?("::") || root_constant?(invocation.resolved_receiver, name: "Object")
        end

        def kernel_require?
          invocation.on_self? || root_constant?(invocation.resolved_receiver, name: "Kernel")
        end

        def library_token(token)
          token if token&.str_type? && arel_library?(token.value)
        end

        def arel_library?(path)
          path == "arel" || path == "arel.rb" || path.start_with?("arel/")
        end
    end
end

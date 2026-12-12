# Rails owns the controller dispatch sequence. Use callbacks for action behavior and controller middleware for work
# that needs to run before callbacks.
#
# @example
#   # bad
#   def process_action(...)
#     I18n.with_locale(locale_for_request) { super }
#   end
#
#   # good
#   around_action :switch_locale
#
#   def switch_locale(&action)
#     I18n.with_locale(locale_for_request, &action)
#   end
class RuboCop::Cop::Callbacksystems::NoProcessActionOverride < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis
  include RuboCop::Callbacksystems::Rails::ActionController

  MESSAGE =
    "Avoid overriding `process_action`. Use a controller callback for action behavior " \
      "or controller middleware for work that must run before callbacks."
  INSTANCE_INSTALLATIONS = %i[ alias_method define_method ]
  RESTRICT_ON_SEND = INSTANCE_INSTALLATIONS | RuboCop::Callbacksystems::Methods::ReflectiveCall::REFLECTIVE_INVOCATIONS

  def on_def(node)
    add_offense(node.loc.name, message: MESSAGE) if node.method?(PROCESS_ACTION) && dispatcher_override?(node)
  end

  def on_send(node)
    report Installation.new(node, declarations:) { controller_owner?(it) }
  end

  alias on_csend on_send

  alias on_alias on_send

  private
    def dispatcher_override?(node)
      RuboCop::Callbacksystems::ClassStructure::ClassReceiver.new(nil, at: node, declarations:)
        .instance_definition_owners.any? { controller_owner?(it) }
    end

    class Installation
      include RuboCop::Callbacksystems::Helpers
      include RuboCop::Callbacksystems::Rails::ActionController

      def initialize(node, declarations:, &controller_owner)
        @node = node
        @declarations = declarations
        @controller_owner = controller_owner
        @invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(node)
      end

      def offense
        if (selector = dispatcher_selector) && installs_on_controller?
          RuboCop::Callbacksystems::Offense.new(selector, MESSAGE)
        end
      end

      private
        attr_reader :node, :declarations, :controller_owner, :invocation

        def dispatcher_selector
          if node.alias_type?
            name = method_alias_arguments_of(node).first
            name if literal_method_name_of(name) == PROCESS_ACTION
          elsif invocation.method?(*INSTANCE_INSTALLATIONS) && invocation.installed_name == PROCESS_ACTION
            invocation.first_argument
          end
        end

        def installs_on_controller?
          RuboCop::Callbacksystems::ClassStructure::ClassReceiver
            .new(invocation&.resolved_receiver, at: node, declarations:)
            .definitions.any?(&controller_owner)
        end
    end
end

# Standard validation macros expose the attribute and its constraints on the model.
#
# @example
#   # bad
#   validate :check_email
#   def check_email
#     errors.add(:email, :blank) if email.blank?
#   end
#
#   # good
#   validates :email, presence: true
class RuboCop::Cop::Callbacksystems::PreferDeclarativeValidations < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  MESSAGE = "Use the standard Rails %<validator>s validator for this attribute."

  def on_new_investigation
    super
    @models = {}.compare_by_identity
  end

  def on_def(node)
    if node.body && direct_instance_method?(node)
      owner = enclosing_class_or_module_of(node)
      if owner.class_type? && model_of(owner).validation&.named_validation?(node)
        report_each Checks.new(node, record: records.model_for(owner.identifier), model: model_of(owner))
      end
    end
  end

  private
    def model_of(owner)
      @models.fetch(owner) do
        @models[owner] = RuboCop::Callbacksystems::Rails::Validation::Model.new(owner, declarations:)
      end
    end

    class Checks
      include RuboCop::Callbacksystems::Helpers

      def initialize(node, record:, model:)
        @node = node
        @record = record
        @model = model
      end

      def each_offense
        statements_in(node.body).grep(RuboCop::AST::IfNode).each do |statement|
          report = Check.new(statement, record:, model:).offense
          yield report if report
        end
      end

      private
        attr_reader :node, :record, :model
    end

    class Check
      include RuboCop::Callbacksystems::Helpers

      def initialize(node, record:, model:)
        @node = node
        @record = record
        @model = model
      end

      def offense
        if attribute_error? && validator
          RuboCop::Callbacksystems::Offense.new(add, format(MESSAGE, validator: validator))
        end
      end

      private
        attr_reader :node, :record, :model

        delegate :condition, to: :node, private: true

        def attribute_error?
          other_branch.nil? && errors_add? && specific_error?
        end

        def other_branch
          node.else_branch
        end

        def errors_add?
          invocation&.method?(:add) && errors_accessor_of(invocation.receiver)&.on_self?
        end

        def invocation
          @invocation ||= RuboCop::Callbacksystems::Methods::ReflectiveCall.of(add)
        end

        def add
          node.if_branch
        end

        def specific_error?
          invocation.arguments.size == 2 && invocation.arguments.all?(&:sym_type?) && attribute_name != :base
        end

        def attribute_name
          invocation.first_argument.value
        end

        def validator
          if condition.send_type?
            node.unless? ? unless_validator : if_validator
          end
        end

        def unless_validator
          if format_check?
            :format
          elsif literal_collection_check?(:inclusion)
            :inclusion
          end
        end

        def format_check?
          condition.method?(:match?) && regexp_argument? && error?(:invalid)
        end

        def regexp_argument?
          attribute?(condition.receiver) && condition.arguments.one? && condition.first_argument.regexp_type?
        end

        def attribute?(expression)
          call_on_self?(expression) && expression.arguments.empty? && expression.method?(attribute_name) &&
            model.default_attribute_reader?
        end

        def error?(type)
          invocation.last_argument.value == type
        end

        def literal_collection_check?(error)
          condition.method?(:include?) && literal_options? && error?(error) && model.scalar_attribute?(attribute_name)
        end

        def literal_options?
          literal_collection? && condition.arguments.one? && attribute?(condition.first_argument)
        end

        def literal_collection?
          condition.receiver&.array_type? && condition.receiver.recursive_basic_literal?
        end

        def if_validator
          if presence_check?
            :presence
          elsif absence_check?
            :absence
          elsif literal_collection_check?(:exclusion)
            :exclusion
          elsif %i[ > < ].include?(condition.method_name) && length_comparison?
            :length
          end
        end

        def presence_check?
          plain_attribute_check?(:blank?) && error?(:blank) && !association?
        end

        def plain_attribute_check?(name)
          condition.method?(name) && condition.arguments.empty? && attribute?(condition.receiver)
        end

        def association?
          record.associations.any? { it.name == attribute_name }
        end

        def absence_check?
          plain_attribute_check?(:present?) && error?(:present) && !association?
        end

        def length_comparison?
          attribute_length?(condition.receiver) && integer_bound? &&
            matching_length_error?(condition.method_name)
        end

        def attribute_length?(length)
          length.send_type? && length.method?(:length) && length.arguments.empty? && attribute?(length.receiver)
        end

        def integer_bound?
          condition.arguments.one? && nonnegative_integer?(condition.first_argument)
        end

        def nonnegative_integer?(argument)
          argument.int_type? && argument.value >= 0
        end

        def matching_length_error?(operator)
          error?(operator == :> ? :too_long : :too_short)
        end
    end
end

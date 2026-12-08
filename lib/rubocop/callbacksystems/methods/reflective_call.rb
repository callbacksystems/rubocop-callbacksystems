# A direct Ruby call or a reflective call with a literal selector.
class RuboCop::Callbacksystems::Methods::ReflectiveCall
  include RuboCop::Callbacksystems::Helpers

  METHOD_INVOCATIONS = %i[ call [] === ]
  REFLECTIVE_INVOCATIONS = METHOD_INVOCATIONS | RuboCop::Callbacksystems::Methods::Macros::REFLECTIVE_DISPATCH
  SINGLETON_DEFINITION_CALLS = REFLECTIVE_INVOCATIONS | RuboCop::Callbacksystems::Methods::Macros::DYNAMIC_DEFINITIONS

  attr_reader :argument_bindings

  class << self
    def of(node, argument_bindings: nil)
      new(node, argument_bindings:) if node&.call_type?
    end

    def singleton_definition_of(node)
      if node&.call_type? && SINGLETON_DEFINITION_CALLS.include?(node.method_name)
        SingletonDefinition.of(new(node))
      end
    end

    def bound_method_lookup_of(reference)
      Bindings.new(reference).exact
    end

    def selector_of(node)
      RuboCop::Callbacksystems::Helpers.literal_method_name_of(selector_value_of(node))
    end

    def selectors_in(names, argument:)
      Selector.new(selector_value_of(argument)).matches_in(names)
    end

    private
      def selector_value_of(node)
        RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(node)
      end
  end

  def initialize(node, argument_bindings: nil)
    @node = node
    @argument_bindings = argument_bindings
  end

  def possible_kernel_receiver?
    if on_self?
      true
    elsif (reference = resolved_receiver).const_type?
      name = block_given? ? yield(reference) : unrooted_constant_name_of(reference)
      name == "Kernel"
    else
      false
    end
  end

  def on_self?
    self_at?(receiver)
  end

  def receiver
    bound_lookup ? bound_lookup.receiver : node.receiver
  end

  def resolved_receiver
    resolved_reference(receiver)
  end

  def method?(*names)
    names.include?(operation)
  end

  def operation
    if bound_lookup || dispatched?
      self.class.selector_of(selector_argument)
    else
      node.method_name
    end
  end

  def operation_location
    if bound_lookup || dispatched?
      selector_argument&.source_range
    else
      node.loc.selector
    end
  end

  def with_block?
    block_supplied?(node)
  end

  def could_call_on_self?(name, boundary:)
    possible_receivers_for(name, boundary:).any? { self_at?(it) }
  end

  def possible_receivers_for(name, boundary:)
    if method_invocation? && name != outer_selector
      bindings.possible.select { matching_lookup?(it, name:, boundary:) }.map(&:receiver)
    elsif direct_call_to?(name, boundary:)
      [ receiver ]
    else
      []
    end
  end

  def selector_can_name?(names, argument: selector_argument)
    selectors_in(names, argument:).any?
  end

  def selectors_in(names, argument: selector_argument)
    self.class.selectors_in(names, argument:)
  end

  def installed_name
    literal_method_name_of(first_argument)
  end

  def first_argument
    arguments.first
  end

  def arguments
    dispatched? ? arguments_after_selector : expanded_arguments
  end

  def last_argument
    arguments.last
  end

  protected
    def in_context?(boundary:)
      self_preserved_between?(node, boundary:)
    end

  private
    attr_reader :node

    def self_at?(reference)
      resolved = resolved_reference(reference)
      if resolved.equal?(reference)
        self_receiver?(reference)
      else
        resolved.self_type? && same_self?(resolved, reference:)
      end
    end

    def resolved_reference(reference)
      if reference&.lvar_type?
        RuboCop::Callbacksystems::Execution::LocalValue.resolve(reference) || reference
      else
        reference
      end
    end

    def same_self?(origin, reference:)
      scope = reference.each_ancestor.find { it.source_range.contains?(origin.source_range) }
      self_preserved_between?(origin, boundary: scope) && self_preserved_between?(reference, boundary: scope)
    end

    def bound_lookup
      bindings.exact if method_invocation?
    end

    def method_invocation?
      METHOD_INVOCATIONS.include?(outer_selector)
    end

    def outer_selector
      dispatched? ? self.class.selector_of(expanded_arguments.first) : node.method_name
    end

    def dispatched?
      RuboCop::Callbacksystems::Methods::Macros::REFLECTIVE_DISPATCH.include?(node.method_name)
    end

    def expanded_arguments
      @expanded_arguments ||= begin
        splats = RuboCop::Callbacksystems::Execution::PositionalSplats.new \
          forwarded_arguments, through: node, bindings: argument_bindings
        argument_bindings ? splats.resolved : splats.expanded
      end
    end

    def forwarded_arguments
      if argument_bindings.respond_to?(:invocation_at) && (invocation = argument_bindings.invocation_at(node))
        forwarding = RuboCop::Callbacksystems::Execution::ForwardedArguments.new \
          invocation, through: node, bindings: argument_bindings
        forwarding.expand(node.arguments) || node.arguments
      else
        node.arguments
      end
    end

    def bindings
      @bindings ||= Bindings.new(node.receiver)
    end

    def selector_argument
      if bound_lookup
        bound_lookup.first_argument
      elsif dispatched?
        expanded_arguments.first
      else
        node.first_argument
      end
    end

    def matching_lookup?(lookup, name:, boundary:)
      lookup.in_context?(boundary:) && lookup.selector_can_name?([ name ], argument: lookup.first_argument)
    end

    def direct_call_to?(name, boundary:)
      if in_context?(boundary:)
        dispatched? ? selector_can_name?([ name ], argument: expanded_arguments.first) : node.method?(name)
      end
    end

    def arguments_after_selector
      inputs = expanded_arguments
      inputs.first&.type?(:splat, :forwarded_args, :forwarded_restarg) ? inputs : inputs.drop(1)
    end

    class Bindings
      def initialize(receiver)
        @receiver = receiver
      end

      def possible
        @possible ||= candidates.filter_map { lookup_of(it) if it.call_type? }
      end

      def exact
        return @exact if defined?(@exact)

        @exact = exact_receiver.then { lookup_of(it) if it&.call_type? }
      end

      private
        attr_reader :receiver

        def candidates
          Enumerator.new do |values|
            pending = [ receiver ]
            visited = {}.compare_by_identity
            until pending.empty?
              candidate = pending.pop
              next if candidate.nil? || visited.key?(candidate)

              visited[candidate] = true
              values << candidate
              pending.concat(alternatives_of(candidate))
            end
          end
        end

        def alternatives_of(value)
          case value.type
          when :lvar then local_value(value).possible_expressions
          when :if then value.branches
          when :begin, :kwbegin then [ value.children.last ]
          when :and, :or then value.children
          else []
          end
        end

        def local_value(node)
          RuboCop::Callbacksystems::Execution::LocalValue.new(node)
        end

        def lookup_of(call)
          lookup = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
          if RuboCop::Callbacksystems::Methods::Macros::BOUND_METHOD_LOOKUPS.include?(lookup.operation) &&
              lookup.arguments.one?
            lookup
          end
        end

        def exact_receiver
          RuboCop::Callbacksystems::Execution::LocalValue.resolve(receiver)
        end
    end

    # Literal pieces of an interpolated name must be present in the eventual selector.
    class SingletonDefinition
      delegate :first_argument, :installed_name, :selector_can_name?, to: :invocation
      delegate :receiver, :resolved_receiver, to: :target

      class << self
        def of(invocation)
          if invocation.method?(RuboCop::Callbacksystems::Methods::Macros::SINGLETON_DEFINITION)
            new(invocation, target: invocation)
          elsif invocation.method?(:define_method) && (singleton_class = singleton_class_of(invocation))
            new(invocation, target: singleton_class)
          end
        end

        private
          def singleton_class_of(invocation)
            RuboCop::Callbacksystems::Helpers.singleton_class_invocation_of(invocation.receiver)
          end
      end

      def initialize(invocation, target:)
        @invocation = invocation
        @target = target
      end

      private
        attr_reader :invocation, :target
    end

    class Selector
      def initialize(node)
        @node = node
      end

      def matches_in(names)
        case node&.type
        when :str, :sym then literal_matches_in(names)
        when :dstr, :dsym then names.select { pattern.match?(it.to_s.b) }
        else names
        end
      end

      private
        attr_reader :node

        def literal_matches_in(names)
          value = node.value.to_s
          value.valid_encoding? ? names.select { it.to_s == value } : names
        end

        def pattern
          @pattern ||= /\A#{node.children.map { it.str_type? ? Regexp.escape(it.value.b) : ".*" }.join}\z/m
        end
    end
end

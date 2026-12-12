# A local read with a visible assignment or a statically identifiable first block parameter.
class RuboCop::Callbacksystems::Execution::LocalValue
  include RuboCop::Callbacksystems::Helpers

  class << self
    def resolve_stable(node, through: nil, bindings: nil)
      return bindings.value_of(node, through:) if bindings

      resolved = resolve(node)
      if resolved&.type?(:sym, :nil, :boolean)
        resolved
      else
        resolve_unmodified(node, through: through || node) || node
      end
    end

    def resolve(node)
      ReadChain.new(node).value
    end

    def resolve_unmodified(node, through: node)
      ReadChain.new(node, through:).value
    end

    def reassigned_value_of(parameter, at:)
      new(at, name: parameter.name).expression if parameter.name
    end

    def binding_block_of(node, optional: false)
      terminal = original_read_of(node)
      new(terminal).binding_block(optional:) if terminal
    end

    def original_read_of(node, through: nil)
      ReadChain.new(node, through:).original_read
    end
  end

  def initialize(read, within: nil, name: nil)
    @read = read
    @within = within
    @parameter_name = name
  end

  def unmodified_expression(through: read)
    value = expression
    value if value && unobserved_since?(reaching_assignment, through:)
  end

  def expression
    expression_of(reaching_assignment)
  end

  def unobserved_since?(origin, through: read, from: origin.source_range.end_pos)
    !used_in?(from...Observation.new(through, assignment: origin, scope_body:).end_position)
  end

  def possible_expressions
    if (assignment = reaching_assignment)
      [ expression_of(assignment) ].compact
    else
      assignments.select { unshadowed?(it) }.filter_map { expression_of(it) }
    end
  end

  def possibly_assigned_before?
    assignments.any? do |assignment|
      assignment.source_range.begin_pos < read.source_range.begin_pos && unshadowed?(assignment)
    end
  end

  def binding_call
    binding_block&.send_node
  end

  def binding_block(optional: false)
    if scope && assignments.empty?
      block = blocks.find { it.argument_list.any? { named_argument?(it) } }
      block if block && first_parameter?(block, optional:)
    end
  end

  def reads_parameter?(parameter)
    if parameter && parameter_in_scope?(parameter)
      if (value = expression)
        self.class.new(value).reads_parameter?(parameter)
      else
        original_parameter?(parameter)
      end
    end
  end

  def reads_untouched_parameter?(parameter)
    parameter_in_scope?(parameter) && original_parameter?(parameter) &&
      !used_in?(scope_body.source_range.begin_pos...scope_body.source_range.end_pos)
  end

  private
    attr_reader :read, :within, :parameter_name

    def expression_of(assignment)
      assignment.expression if assignment&.lvasgn_type?
    end

    def reaching_assignment
      return @reaching_assignment if defined?(@reaching_assignment)

      @reaching_assignment = if assignments.one? || linear_assignments?
        assignments.rfind { precedes_read?(it) && unshadowed?(it) }
      end
    end

    def assignments
      @assignments ||= local_writes_in(scope_body, name:).select do |assignment|
        local_variable_scope_of(assignment).equal?(scope)
      end
    end

    def scope_body
      within || (lexical_definition?(scope) ? scope.body : scope)
    end

    def scope
      @scope ||= local_variable_scope_of(read)
    end

    def name
      parameter_name || read.name
    end

    def linear_assignments?
      scope_body&.begin_type? && assignments.all? { it.parent.equal?(scope_body) } &&
        read.each_ancestor.take_while { !it.equal?(scope_body) }.none? { repeated_execution_scope?(it) }
    end

    def precedes_read?(assignment)
      assignment_sequence_contains_read?(assignment) &&
        assignment.source_range.end_pos <= read.source_range.begin_pos
    end

    def assignment_sequence_contains_read?(assignment)
      parent = assignment.parent
      (parent.begin_type? && read.each_ancestor.any? { it.equal?(parent) }) ||
        assigned_in_enclosing_condition?(assignment)
    end

    def assigned_in_enclosing_condition?(assignment)
      expression = assignment.parent.begin_type? ? assignment.parent : assignment
      conditional = expression.parent
      conditional&.if_type? && conditional.condition.equal?(expression) &&
        read.each_ancestor.any? { it.equal?(conditional) }
    end

    def unshadowed?(assignment)
      boundary = assignment.each_ancestor(:any_block).first || scope
      !name_rebound_between?(name, node: read, boundary:)
    end

    def used_in?(interval)
      nodes_in(scope_body, :lvar).any? do |use|
        use.name == name && !use.equal?(read) && interval.cover?(use.source_range.begin_pos)
      end
    end

    def blocks
      read.each_ancestor.take_while { !it.equal?(scope) || any_block_type?(it) }
        .select { any_block_type?(it) && block_body_contains?(it, read) }
    end

    def named_argument?(argument)
      argument.respond_to?(:name) && argument.name == name
    end

    def first_parameter?(block, optional:)
      parameter = block.argument_list.first
      types = %i[ arg lvar ]
      types << :optarg if optional && zero_arity_block?(block)
      parameter.type?(*types) && parameter.name == name
    end

    def parameter_in_scope?(parameter)
      read&.lvar_type? && scope.equal?(parameter.parent.parent)
    end

    def original_parameter?(parameter)
      name == parameter.name && !name_rebound_between?(name, node: read, boundary: scope) &&
        !possibly_assigned_before?
    end

    class ReadChain
      def initialize(read, through: nil)
        @read = read
        @through = through
      end

      def value
        expressions.find { !it&.lvar_type? }
      end

      def original_read
        expressions.take_while { it&.lvar_type? }.last
      end

      private
        attr_reader :read, :through

        def expressions
          Enumerator.produce(read) do |node|
            value = RuboCop::Callbacksystems::Execution::LocalValue.new(node)
            through ? value.unmodified_expression(through:) : value.expression
          end
        end
    end

    # Bounds the time in which another use could change the value before the observed read.
    class Observation
      include RuboCop::Callbacksystems::Helpers

      def initialize(boundary, assignment:, scope_body:)
        @boundary = boundary
        @assignment = assignment
        @scope_body = scope_body
      end

      def end_position
        if deferred_blocks.empty?
          immediate_end
        else
          observed_invocation_end || scope_body.source_range.end_pos
        end
      end

      protected
        def deferred_blocks
          @deferred_blocks ||= intervening_scopes.select { any_block_type?(it) && block_body_contains?(it, boundary) }
        end

      private
        attr_reader :boundary, :assignment, :scope_body

        def intervening_scopes
          @intervening_scopes ||= boundary.each_ancestor.take_while do |ancestor|
            !ancestor.equal?(assignment) && !ancestor.source_range.contains?(assignment.source_range)
          end
        end

        def immediate_end
          (intervening_scopes.rfind { can_execute_again?(it) } || boundary).source_range.end_pos
        end

        def can_execute_again?(node)
          loop_type?(node) || (node.rescue_type? && nodes_in(node, :retry).any? { retries?(it, node:) })
        end

        def retries?(retry_node, node:)
          retry_node.each_ancestor(:rescue).first.equal?(node)
        end

        def observed_invocation_end
          if deferred_blocks.one? && deferred_callable_block?(deferred_blocks.first)
            calls = RuboCop::Callbacksystems::Execution::LocalCallable.new(deferred_blocks.first).calls
            observations = calls&.map { self.class.new(it, assignment:, scope_body:) }
            observations.map(&:end_position).max if observations&.all? { it.deferred_blocks.empty? }
          end
        end
    end
end

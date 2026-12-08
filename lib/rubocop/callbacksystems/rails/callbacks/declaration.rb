# A Rails DSL call with the option proxies that can supply its keyword arguments.
class RuboCop::Callbacksystems::Rails::Callbacks::Declaration
  include RuboCop::Callbacksystems::Rails::Callbacks

  attr_reader :statement, :invocation

  class << self
    def in_body(body, scopes: [], target: nil, bindings: nil)
      reachable = RuboCop::Callbacksystems::Execution::Returns.through \
        RuboCop::Callbacksystems::Helpers.statements_in(body), bindings:, include_next: true
      reachable.flat_map { new(it, scopes:, target:, bindings:).expanded }
    end

    def in_lexical_scope(statement)
      scopes = option_blocks_around(statement).reverse_each.with_object([]) do |block, active|
        scope = new(block, scopes: active.dup)
        active << scope if scope.on_target?
      end
      new(statement, scopes:)
    end

    def guarded_in(entry, declarations:, bindings: nil)
      guarded_at(entry.statement, target: Target.new(entry.site.owner, declarations:), bindings:)
    end

    def guarded_at(statement, target:, bindings: nil)
      new(statement, target:, bindings:).expanded.flat_map(&:guarded)
    end

    private
      def option_blocks_around(statement)
        helpers = RuboCop::Callbacksystems::Helpers
        statement.each_ancestor.take_while { !helpers.lexical_definition?(it) }.select do |block|
          if helpers.any_block_type?(block) && helpers.block_body_contains?(block, statement)
            RuboCop::Callbacksystems::Methods::ReflectiveCall.new(block.send_node)
              .method?(RuboCop::Callbacksystems::Rails::Callbacks::OPTIONS_METHOD)
          end
        end
      end
  end

  def initialize(statement, scopes: [], target: nil, bindings: nil, invocation: nil)
    @statement = statement
    @invocation = invocation ||
      RuboCop::Callbacksystems::Methods::ReflectiveCall.of(call_of(statement), argument_bindings: bindings)
    @scopes = scopes
    @target = target
    @bindings = bindings
  end

  def with_invocation(invocation)
    self.class.new(statement, scopes:, target:, bindings:, invocation:)
  end

  def expanded
    if option_call? && expandable_block?
      self.class.in_body(option_block.body, scopes: [ *scopes_at(option_block), self ], target:, bindings:)
    else
      [ self ]
    end
  end

  def within(body)
    self.class.in_body(body, scopes:, target:, bindings:)
  end

  def guarded
    Guarded.new(declaration: self, conditional: false, bindings:).expanded
  end

  def same_sequence_as?(other)
    parent.equal?(other.statement.parent) && parent.type?(:begin, :kwbegin) && scopes == other.scopes
  end

  def on_target?
    invocation && (direct_target? || explicit_proxy)
  end

  def keyword_options
    if option_proxy
      options
    else
      argument_list.keyword_options
    end
  end

  def options
    @options ||= callback_options_for(*option_calls, through: statement)
  end

  def proxied_arguments
    if option_proxy
      [ *positional_arguments, options.argument, *argument_list.values.select(&:block_pass_type?) ].compact
    end
  end

  def positional_arguments
    if option_proxy
      argument_list.filter_values.reject(&:block_pass_type?)
    else
      argument_list.positional_values
    end
  end

  protected
    attr_reader :scopes, :bindings

    def option_block
      @option_block ||= if any_block_type?(statement)
        statement
      elsif invocation.last_argument&.block_pass_type?
        reference = callback_reference_of(invocation.last_argument, bindings:)
        reference if any_block_type?(reference)
      end
    end

    def option_calls
      @option_calls ||= [ *option_proxy&.option_calls, invocation ]
    end

    def returned_proxy?
      option_call? && !invocation.with_block?
    end

  private
    attr_reader :target

    delegate :parent, to: :statement, private: true
    delegate :receiver, :resolved_receiver, to: :invocation, private: true

    def option_call?
      invocation&.method?(OPTIONS_METHOD) && on_target?
    end

    def expandable_block?
      option_block && scopes.none? { it.option_block.equal?(option_block) }
    end

    def scopes_at(source)
      ancestors = source.each_ancestor.to_set(&:object_id)
      scopes.select { ancestors.include?(it.option_block.object_id) }
    end

    def direct_target?
      self_receiver?(resolved_receiver) || target&.matches?(resolved_receiver)
    end

    def explicit_proxy
      block_proxy || returned_proxy
    end

    def block_proxy
      if scopes.any?
        block = RuboCop::Callbacksystems::Execution::LocalValue.binding_block_of(receiver, optional: true)
        scopes.find { it.option_block.equal?(block) }
      end
    end

    def returned_proxy
      proxy = self.class.new(resolved_receiver, scopes: scopes_at(resolved_receiver), target:, bindings:)
      proxy if proxy.returned_proxy?
    end

    def option_proxy
      if self_receiver?(resolved_receiver)
        receiver_scopes = resolved_receiver.equal?(receiver) ? scopes : scopes_at(resolved_receiver)
        receiver_scopes.rfind { implicit_proxy?(it.option_block) }
      else
        explicit_proxy
      end
    end

    def implicit_proxy?(block)
      !block.method?(:lambda) && zero_arity_block?(block)
    end

    def argument_list
      @argument_list ||= callback_argument_list(invocation, through: statement)
    end

    class Guarded < Data.define(:declaration, :conditional, :bindings)
      def expanded
        if (branches = RuboCop::Callbacksystems::Execution::ConditionalBranches.of(statement, bindings:))
          conditional_branches(branches)
        elsif statement.type?(:case, :case_match)
          statement.branches.flat_map { expand_branch(it, uncertain: true) }
        else
          [ self ]
        end
      end

      private
        delegate :statement, to: :declaration, private: true

        def conditional_branches(branches)
          conditions = expand_branch(branches.condition)
          if RuboCop::Callbacksystems::Execution::Returns.guaranteed?(branches.condition, include_next: true, bindings:)
            conditions
          else
            conditions + branches.to_a.flat_map { expand_branch(it, uncertain: !branches.known?) }
          end
        end

        def expand_branch(body, uncertain: false)
          declaration.within(body).flat_map do |entry|
            with(declaration: entry, conditional: conditional || uncertain).expanded
          end
        end
    end

    class Target
      def initialize(owner, declarations:)
        @declarations = declarations
        @name = declarations.qualified_name_of(owner)
      end

      def matches?(receiver)
        receiver&.const_type? && declarations.resolved_name_of(receiver) == name
      end

      private
        attr_reader :declarations, :name
    end
end

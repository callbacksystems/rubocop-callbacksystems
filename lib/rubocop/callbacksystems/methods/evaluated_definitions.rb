# Method table changes visible in an evaluation body. An entry without a name preserves an opaque effect.
class RuboCop::Callbacksystems::Methods::EvaluatedDefinitions
  include RuboCop::Callbacksystems::Helpers

  READS = %i[
    binding instance_method public_instance_method method public_method
    instance_methods private_instance_methods protected_instance_methods public_instance_methods
  ]

  class << self
    def effects_in(body)
      Body.new(body).effects
    end
  end

  def initialize(node, source:)
    @node = node
    @source = source
  end

  def effects
    if node.block_literal?
      self.class.effects_in(node.parent.body)
    elsif source
      literal_effects
    else
      [ Effect::OPAQUE ]
    end
  end

  private
    attr_reader :node, :source

    def literal_effects
      parsed = RuboCop::AST::ProcessedSource.new(source, RUBY_VERSION.to_f)
      parsed.valid_syntax? ? self.class.effects_in(parsed.ast) : [ Effect::OPAQUE ]
    end

    class Effect < Data.define(:name, :receiver, :kind)
      OPAQUE = new(nil, nil, :installation)

      def unqualified_change_to?(names)
        receiver.nil? && (name.nil? || names.include?(name)) && kind != :visibility
      end
    end

    class Body
      include RuboCop::Callbacksystems::Helpers

      def initialize(root)
        @pending = [ root ].compact
      end

      def effects
        [].tap do |result|
          until pending.empty?
            @current = pending.pop
            result.concat(current_effects)
          end
        end
      end

      private
        attr_reader :pending, :current

        def current_effects
          case current.type
          when :def then [ Effect.new(current.method_name, nil, :installation) ]
          when :defs then [ Effect.new(current.method_name, explicit_receiver, :installation) ]
          when :alias then [ Effect.new(alias_name, nil, :installation) ]
          when :class, :module, :sclass then [ Effect::OPAQUE ]
          when :send, :csend then call_effects
          else
            queue_children
            []
          end
        end

        def explicit_receiver
          current.receiver unless current.receiver.self_type?
        end

        def alias_name
          literal_method_name_of(method_alias_arguments_of(current).first)
        end

        def call_effects
          queue_children
          CallEffects.new(current).effects
        end

        def queue_children
          pending.concat(children)
        end

        def children
          if deferred_callable_block?(current) || method_definition_block?(current)
            immediate_inputs_of(current) + [ current.send_node ]
          else
            current.each_child_node.to_a
          end
        end
    end

    class CallEffects
      include RuboCop::Callbacksystems::Helpers

      def initialize(node)
        @node = node
        @call = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
      end

      def effects
        if RuboCop::Callbacksystems::Methods::Macros::METHOD_INSTALLATION.include?(call.operation)
          [ Effect.new(call.installed_name, receiver, :installation) ]
        elsif (kind = named_change_kind)
          call.arguments.map { Effect.new(literal_method_name_of(it), receiver, kind) }
        elsif RuboCop::Callbacksystems::Methods::Macros::ACCESSORS.include?(call.operation)
          accessor_effects
        elsif uncertain?
          [ Effect.new(nil, receiver, :installation) ]
        else
          []
        end
      end

      private
        attr_reader :node, :call

        def receiver
          node.receiver unless call_on_self?(node)
        end

        def named_change_kind
          RuboCop::Callbacksystems::Methods::Macros::NAMED_METHOD_CHANGES[call.operation]
        end

        def accessor_effects
          # Only reader names can pair with a conventional bang method.
          if call.operation == :attr_writer
            []
          else
            call.arguments.map { Effect.new(literal_method_name_of(it), receiver, :installation) }
          end
        end

        def uncertain?
          RuboCop::Callbacksystems::Methods::Macros::EVALUATORS.include?(call.operation) ||
            unknown_receiverless_call? || invoked_callable?
        end

        def unknown_receiverless_call?
          call_on_self?(node) && READS.exclude?(call.operation) && !deferred_constructor?
        end

        def deferred_constructor?
          deferred_callable_block?(node.parent) && node.parent.send_node.equal?(node)
        end

        def invoked_callable?
          call.operation == :call && deferred_callable_block?(statements_in(node.receiver).last)
        end
    end
end

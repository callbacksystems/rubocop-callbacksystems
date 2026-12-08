# Keyword options in Ruby's evaluation order. A later opaque input can replace an earlier explicit pair.
class RuboCop::Callbacksystems::Hashes::KeywordOptions
  KEYWORD_PARAMETERS = %i[ kwarg kwoptarg kwrestarg kwnilarg forward_arg ]

  attr_reader :elements

  class << self
    def pair(name, value:)
      RuboCop::AST::PairNode.new(:pair, [ RuboCop::AST::SymbolNode.new(:sym, [ name ]), value ])
    end

    def empty_keyword_rest?(node, through: nil, bindings: nil)
      bare_hash?(node) && node.children.all?(&:kwsplat_type?) &&
        resolving_splats(node, through:, bindings:).elements.empty?
    end

    def bare_hash?(node)
      node.is_a?(Argument) || (node&.hash_type? && node.parent&.type?(:send, :csend, :super, :yield) && !node.braces?)
    end

    def resolving_splats(*hashes, through: nil, bindings: nil)
      new(*hashes) do |value|
        RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(value, through:, bindings:)
      end
    end

    def argument_hash?(node, parameters:)
      bare_hash?(node) && accepted_by?(parameters)
    end

    def accepted_by?(parameters)
      parameters.any? { it.type?(*KEYWORD_PARAMETERS) }
    end

    def positional_value(node)
      bare_hash?(node) ? node.updated : node
    end
  end

  def initialize(*hashes, &resolve_splat)
    @elements = hashes.compact.flat_map { elements_of(it, &resolve_splat) }
  end

  def known?(key)
    option_for(key).present? || elements.none? { unknown_option?(it) }
  end

  def option_for(key)
    explicit = explicit_options_for(key).last

    explicit unless unknown_option_follows?(explicit)
  end

  def explicit_options_for(key)
    elements.select { it.pair_type? && it.key.sym_type? && it.key.value == key }
  end

  def argument(preserve_empty: false)
    Argument.new(:hash, effective_elements) if preserve_empty || elements.any?
  end

  def effective_elements
    @effective_elements ||= begin
      seen = Set.new
      elements.reverse_each.reject { (key = literal_key_of(it)) && !seen.add?(key) }.reverse
    end
  end

  private
    Argument = Class.new(RuboCop::AST::HashNode)

    def elements_of(node, &resolve_splat)
      if node.hash_type?
        node.children.flat_map { elements_of(it, &resolve_splat) }
      elsif node.type?(:kwsplat)
        splatted_elements(node, &resolve_splat)
      else
        [ node ]
      end
    end

    def splatted_elements(node, &resolve_splat)
      value = node.children.first
      resolved = resolve_splat&.call(value) || value
      case resolved.type
      when :hash then elements_of(resolved, &resolve_splat)
      when :nil then []
      else [ node ]
      end
    end

    def unknown_option_follows?(option)
      option && elements.drop(index_of(option) + 1).any? { unknown_option?(it) }
    end

    def index_of(option)
      elements.index { it.equal?(option) }
    end

    # An opaque hash, splat, or non-literal key can supply the option being queried.
    def unknown_option?(element)
      !element.pair_type? || !element.key.type?(:sym, :str, :dstr)
    end

    def literal_key_of(element)
      element.key.value if element.pair_type? && element.key.type?(:sym, :str)
    end
end

class RuboCop::Callbacksystems::ClassStructure::NodeVisibility
  include RuboCop::Callbacksystems::Helpers

  def initialize(node, before: nil)
    @node = node
    @before = before
  end

  def public?
    effective_level == :public
  end

  def effective_level
    explicit_level || (implicitly_private? ? :private : section_level)
  end

  # The visibility of the written section, also used to order definitions in a class body.
  def level
    explicit_level || section_level
  end

  def enclosing_body
    visibility_owner&.body&.then { it if it.type?(:begin, :kwbegin) }
  end

  def enclosing_definition
    node.each_ancestor(:class, :module, :sclass).first
  end

  def level_in(body)
    RuboCop::Callbacksystems::ClassStructure::Visibility.for(body).level_at(node)
  end

  def private?
    effective_level == :private
  end

  def protected?
    effective_level == :protected
  end

  def private_non_predicate?
    effective_level != :public && !node.predicate_method?
  end

  private
    IMPLICITLY_PRIVATE_NAMES = %i[ initialize initialize_clone initialize_copy initialize_dup respond_to_missing? ]

    attr_reader :node, :before

    def explicit_level
      explicitly_assigned_level || level_of_wrapping_modifier
    end

    def explicitly_assigned_level
      assignment_bodies.filter_map do |body|
        RuboCop::Callbacksystems::ClassStructure::Visibility.for(body).assignment_after \
          node, singleton: node.defs_type? || body.equal?(singleton_owner_body), before:
      end.max_by(&:position)&.level
    end

    def assignment_bodies
      [ enclosing_body, singleton_owner_body ].compact.uniq(&:object_id)
    end

    def singleton_owner_body
      singleton_class&.each_ancestor&.find { visibility_owner?(it) }&.body
    end

    def singleton_class
      @singleton_class ||= visibility_owner if visibility_owner&.sclass_type? &&
        visibility_owner.children.first.self_type?
    end

    def visibility_owner
      @visibility_owner ||= node.each_ancestor.find { visibility_owner?(it) }
    end

    def visibility_owner?(candidate)
      candidate.type?(:class, :module, :sclass) || any_block_type?(candidate)
    end

    def level_of_wrapping_modifier
      visibility_applied_to(node.parent, node)
    end

    def implicitly_private?
      node.def_type? && IMPLICITLY_PRIVATE_NAMES.include?(node.method_name) && !enclosing_definition&.sclass_type?
    end

    def section_level
      if !node.defs_type? && enclosing_body
        level_in(enclosing_body)
      else
        :public
      end
    end
end

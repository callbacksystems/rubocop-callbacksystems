# Replays literal mixins on anonymous Ruby types. A probe method exposes lookup order without running application code.
class RuboCop::Callbacksystems::ClassStructure::InstanceLookup
  include RuboCop::Callbacksystems::Helpers

  PROBE = :__callbacksystems_instance_lookup__

  def initialize(chain, declarations:, before: nil, boundary_mixins: [])
    @chain = chain
    @declarations = declarations
    @before = before
    @boundary_mixins = boundary_mixins
    @module_proxies = {}
    @owners_by_proxy = {}.compare_by_identity
    @mixin_extents = {}.compare_by_identity
    @mixin_hooks = MixinHooks.new(declarations)
    @expanding = Set.new
    @fragments_by_owner = {}.compare_by_identity
    @unordered_groups = []
  end

  def unordered_class_fragments
    ordered = class_fragments_in_order.to_set(&:object_id)
    ancestry_fragments.reject { ordered.include?(it.object_id) }
  end

  def class_fragments_in_order
    @class_fragments_in_order ||= begin
      groups = LoadOrder.new(chain.first, ancestry_fragments, loads: declarations.relative_loads).groups
      groups.one? || whole_classes_in_single_files? ? groups.flatten : chain.reverse
    end
  end

  def fragment_order_known?(owner)
    fragment_groups_of(owner).one?
  end

  def unordered_mixins
    owners
    unordered_groups
  end

  def owners
    @owners ||= chain.empty? ? [] : lookup_in(controller_proxy)
  end

  def at(statement)
    self.class.new(declarations.hierarchy_of(enclosing_class_or_module_of(statement)), declarations:, before: statement)
  end

  def dispatch_order_known_at?(position, after: -1, &defines_method)
    uncertain_mixins.none? do |mixin|
      mixin.could_precede?(position, after:) && mixin.could_define_method?(&defines_method)
    end
  end

  def precedes?(statement, later:)
    declarations.precedes?(statement, later:)
  end

  def positions_of_fragment(fragment)
    owners.each_index.select do |position|
      fragments_of(owners[position]).any? { it.equal?(fragment) }
    end
  end

  def fragments_of(owner)
    fragment_groups_of(owner).flatten
  end

  private
    attr_reader :chain, :declarations, :before, :boundary_mixins, :module_proxies, :owners_by_proxy, :expanding,
      :fragments_by_owner, :unordered_groups, :mixin_extents, :mixin_hooks

    def ancestry_fragments
      @ancestry_fragments ||= chain.reverse_each.flat_map { fragments_of(it) }
    end

    def whole_classes_in_single_files?
      chain.all? { |owner| fragments_of(owner).uniq { it.source_range.source_buffer.name }.one? }
    end

    def fragment_groups_of(owner)
      fragments_by_owner[owner] ||= begin
        fragments = declarations.fragments_of(owner).select { available_fragment?(it) }
        LoadOrder.new(chain.first, fragments, loads: declarations.relative_loads)
          .groups(through: (owner if owner.equal?(boundary_owner)))
      end
    end

    def available_fragment?(fragment)
      !before || fragment.equal?(boundary_owner) || precedes?(fragment, later: before) != false
    end

    def boundary_owner
      @boundary_owner ||= enclosing_class_or_module_of(before) if before
    end

    def lookup_in(proxy)
      Enumerator.produce(proxy.instance_method(PROBE), &:super_method).take_while(&:itself)
        .map { owners_by_proxy.fetch(it.owner) }
    end

    def controller_proxy
      chain.reverse_each.reduce(BasicObject) { |parent, owner| proxy_for(owner, type: Class.new(parent)) }
    end

    def proxy_for(owner, type:)
      owners_by_proxy[type] = owner
      type.attr_reader(PROBE)
      groups = mixin_groups_of(owner)
      unordered_groups << groups.map { owners_in_group(it) } if groups.many?
      groups.flatten(1).each do |kind, mixins|
        type.public_send(kind, *mixins)
      end
      mixin_extents[owner] = MixinExtent.new(type)
      type
    end

    def mixin_groups_of(owner)
      fragment_groups_of(owner).filter_map do |fragments|
        mixins = fragments.flat_map { mixins_in(it) }.filter_map do |kind, modules|
          proxies = modules.filter_map { module_proxy_for(it) unless mixin_hooks.custom_attachment?(it, kind:) }
          [ kind, proxies ] if proxies.any?
        end
        mixins.presence
      end
    end

    def mixins_in(owner)
      mixins = declarations.instance_mixins_in(owner.body) { !before || precedes?(it, later: before) != false }
      if owner.equal?(boundary_owner) && boundary_mixins.any?
        [ *mixins, [ before.method_name, boundary_mixins ] ]
      else
        mixins
      end
    end

    def module_proxy_for(mixin)
      name = declarations.qualified_name_of(mixin)
      if expanding.add?(name)
        begin
          module_proxies[name] ||= proxy_for(mixin, type: Module.new)
        ensure
          expanding.delete(name)
        end
      end
    end

    def owners_in_group(group)
      group.flat_map { |_, mixins| mixins.flat_map { lookup_in(it) } }
    end

    def uncertain_mixins
      @uncertain_mixins ||= begin
        evidence = mixin_evidence(through: before)
        owners.each_with_index.flat_map do |owner, position|
          fragments_of(owner).flat_map { evidence.unresolved_in(it) }.flat_map do |mixin|
            extent = mixin_extents.fetch(owner)
            candidates = known_mixin_owners_of(mixin.invocation)
            mixin.kinds.map { PossibleMixin.new(extent.at(position, kind: it), candidates) }
          end
        end
      end
    end

    def mixin_evidence(through: nil, kinds: RuboCop::Callbacksystems::Methods::Macros::INSTANCE_MIXINS)
      MixinEvidence.new(through, self, declarations:, kinds:, hooks: mixin_hooks)
    end

    def known_mixin_owners_of(invocation)
      groups = invocation.arguments.map { declarations.definitions_of(it).select(&:module_type?) }
      if groups.all?(&:any?)
        candidates = declarations.instance_owners_of(groups.flatten, reopenings: true)
        candidates if candidates.all? do |owner|
          mixin_evidence.known_for?(owner) && !mixin_hooks.observable?(owner)
        end
      end
    end

    # Offsets from the receiving method table within its replayed local ancestry.
    class MixinExtent
      def initialize(type)
        ancestors = type.ancestors
        @preceding = ancestors.index(type)
        inherited = type.is_a?(Class) ? type.superclass.ancestors.size : 0
        @following = ancestors.size - preceding - inherited
      end

      def at(position, kind:)
        kind == :prepend ? (position - preceding)..position : (position + 1)..(position + following)
      end

      private
        attr_reader :preceding, :following
    end

    class MixinHooks
      include RuboCop::Callbacksystems::Helpers

      ATTACHMENT = { include: :append_features, prepend: :prepend_features }

      def initialize(declarations)
        @declarations = declarations
        @attachments = {}
      end

      def observable?(owner)
        ATTACHMENT.keys.any? { custom_attachment?(owner, kind: it) } ||
          declarations.fragments_of(owner).any? { statements_in(it.body).any? { concern_instance_hook?(it) } } ||
          declarations.singleton_method_named?(owner, RuboCop::Callbacksystems::Rails::Concern::INSTANCE_BLOCKS)
      end

      def custom_attachment?(owner, kind:)
        attachments.fetch([ owner.object_id, kind ]) do |key|
          attachments[key] = declarations.singleton_method_named?(owner, [ ATTACHMENT.fetch(kind) ]) do |definition|
            framework_concern_definition?(definition)
          end
        end
      end

      private
        attr_reader :declarations, :attachments
    end

    class PossibleMixin < Data.define(:extent, :candidates)
      def could_precede?(position, after:)
        extent.begin <= position && after < extent.end
      end

      def could_define_method?(&defines_method)
        candidates.nil? || candidates.any?(&defines_method)
      end
    end

    class MixinEvidence
      include RuboCop::Callbacksystems::Helpers

      Unresolved = Data.define(:invocation, :kinds)

      def initialize(boundary, lookup, declarations:, kinds:, hooks:)
        @boundary = boundary
        @lookup = lookup
        @declarations = declarations
        @kinds = kinds
        @hooks = hooks
      end

      def known_for?(owner)
        lookup.fragments_of(owner).all? { unresolved_in(it).empty? }
      end

      def unresolved_in(fragment)
        statements = statements_in(fragment.body)
        RuboCop::Callbacksystems::Execution::Immediate.new(fragment.body).sends.filter_map do |call|
          unresolved_mixin(call, fragment:, direct: statements.any? { it.equal?(call) })
        end
      end

      private
        attr_reader :boundary, :lookup, :declarations, :kinds, :hooks

        def unresolved_mixin(call, fragment:, direct:)
          invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
          matching = possible_kinds(invocation).select { invocation.could_call_on_self?(it, boundary: fragment) }
          if matching.any?
            order = boundary ? lookup.precedes?(call, later: boundary) : true
            Unresolved.new(invocation, matching) if order != false && !known_mixin?(invocation, direct: order && direct)
          end
        end

        def possible_kinds(invocation)
          resolved = invocation.operation
          resolved ? kinds.intersection([ resolved ]) : kinds
        end

        def known_mixin?(invocation, direct:)
          direct && invocation.method?(*kinds) &&
            invocation.arguments.all? { known_module?(it, kind: invocation.operation) }
        end

        def known_module?(argument, kind:)
          declarations.definitions_of(argument).any? { it.module_type? && !hooks.custom_attachment?(it, kind:) }
        end
    end

    class LoadOrder
      def initialize(entry, fragments, loads:)
        @entry = entry
        @fragments = fragments
        @loads = loads
      end

      def groups(through: nil)
        through ? [ fragments_through(through) ] : load_groups
      end

      private
        attr_reader :entry, :fragments, :loads

        def fragments_through(boundary)
          prefixes = fragment_orders.compact.filter_map { prefix_of(it, through: boundary) }.uniq
          prefixes.one? ? prefixes.first : prefix_of(groups_by_file.fetch(path_of(boundary)), through: boundary)
        end

        def fragment_orders
          @fragment_orders ||= if loads && groups_by_file.many?
            loads.orders_for(groups_by_file.keys | [ path_of(entry) ]).map { fragments_in(it) }
          else
            []
          end
        end

        def groups_by_file
          @groups_by_file ||= fragments.group_by { path_of(it) }
            .transform_values { |group| group.sort_by { it.source_range.begin_pos } }
        end

        def path_of(node)
          File.expand_path(node.source_range.source_buffer.name)
        end

        def fragments_in(statements)
          if statements.any? { contains?(it, entry) }
            statements.flat_map do |statement|
              groups_by_file.fetch(path_of(statement), []).select { contains?(statement, it) }
            end
          end
        end

        def contains?(statement, node)
          if path_of(statement) == path_of(node)
            statement.source_range.begin_pos <= node.source_range.begin_pos &&
              statement.source_range.end_pos >= node.source_range.end_pos
          end
        end

        def prefix_of(members, through:)
          index = members.index { it.equal?(through) }
          members.take(index + 1) if index
        end

        def load_groups
          case fragment_orders.uniq
          in [ Array => order ] if order.size == fragments.size
            [ order ]
          else
            groups_by_file.values
          end
        end
    end
end

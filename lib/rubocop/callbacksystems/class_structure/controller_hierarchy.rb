# Recognizes Rails controller classes by inheritance, and modules by their instance-side inclusion in those classes.
class RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy
  include RuboCop::Callbacksystems::Helpers

  CallbackPlan = Data.define(:ordered, :unplaced)

  def initialize(declarations)
    @declarations = declarations
    @class_membership = {}.compare_by_identity
    @mixin_membership = {}.compare_by_identity
    @lookups_by_controller = {}.compare_by_identity
    @instance_methods = {}.compare_by_identity
    @callback_plans = {}.compare_by_identity
    @callback_sites = {}.compare_by_identity
  end

  def includes_mixin?(node)
    if node&.module_type?
      mixin_membership.fetch(node) { mixin_membership[node] = included_by_controller?(node) }
    end
  end

  def application_controller?(node)
    includes_class?(node) && node.identifier.short_name.to_s == RuboCop::Callbacksystems::Rails::ClassNames::APPLICATION_CONTROLLER
  end

  def includes_class?(node)
    node&.class_type? && class_membership.fetch(node) { class_membership[node] = rails_ancestry?(node) }
  end

  def public_get_actions_from(controller)
    instance_methods_from(controller).public_methods_named(RuboCop::Callbacksystems::Rails::ActionController::GET_ACTIONS)
  end

  def instance_methods_from(controller)
    instance_methods[controller] ||= RuboCop::Callbacksystems::ClassStructure::InstanceMethods.new \
      instance_lookup_from(controller)
  end

  def callback_sites_using(owner)
    callback_sites[owner] ||= callback_consumers_of(owner).flat_map do |controller|
      plan = callback_plan_from(controller)
      plan.ordered + plan.unplaced
    end
  end

  def callback_plan_from(controller)
    callback_plans[controller] ||= plan_for(instance_lookup_from(controller))
  end

  def class_chain_from(node)
    declarations.hierarchy_of(node)
  end

  def owns_method?(method, in_controller:)
    owner = enclosing_class_or_module_of(method)
    owner.class_type? && declarations.qualified_name_of(owner) == declarations.qualified_name_of(in_controller)
  end

  private
    attr_reader :declarations, :class_membership, :mixin_membership, :instance_methods, :lookups_by_controller,
      :callback_plans, :callback_sites

    def included_by_controller?(node)
      local_mixins.include?(node) || mixins_of(declarations.indexed_class_consumers_of(node)).include?(node)
    end

    def local_mixins
      @local_mixins ||= mixins_of(declarations.local_definitions)
    end

    def mixins_of(owners)
      controllers = owners.select { includes_class?(it) }
      declarations.instance_owners_of(controllers).keep_if(&:module_type?)
    end

    def rails_ancestry?(node)
      declarations.inherits_from? \
        node, framework: RuboCop::Callbacksystems::Rails::ClassNames::ACTION_CONTROLLER_BASES, convention: RuboCop::Callbacksystems::Rails::ClassNames::APPLICATION_CONTROLLER
    end

    def instance_lookup_from(controller)
      lookups_by_controller[controller] ||= RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new \
        class_chain_from(controller), declarations:
    end

    def callback_consumers_of(owner)
      if includes_class?(owner)
        [ owner ]
      elsif owner&.module_type?
        candidates = declarations.local_definitions | declarations.indexed_class_consumers_of(owner)
        candidates.select { mixins_of([ it ]).include?(owner) }
      else
        []
      end
    end

    def plan_for(lookup)
      CallbackPlan.new \
        callback_statements_in(lookup.class_fragments_in_order),
        callback_statements_in(lookup.unordered_class_fragments)
    end

    def callback_statements_in(fragments)
      statements = RuboCop::Callbacksystems::Rails::Concern::Statements.new(fragments, declarations:)
      statements.entries.flat_map { callback_sites_of(it) }
    end

    def callback_sites_of(entry)
      callback_replay.entries_from(entry).map do |guarded, site|
        owner = site.owner
        CallbackSite.new \
          guarded.declaration, declarations.qualified_name_of(owner), callback_ancestry_of(owner), guarded.conditional
      end
    end

    def callback_replay
      @callback_replay ||= RuboCop::Callbacksystems::Rails::Callbacks::HelperCalls.new(declarations)
    end

    def callback_ancestry_of(owner)
      callback_ancestries[owner] ||= declarations.hierarchy_of(owner).to_set { declarations.qualified_name_of(it) }
    end

    def callback_ancestries
      @callback_ancestries ||= {}.compare_by_identity
    end

    class CallbackSite < Data.define(:declaration, :owner, :ancestors, :conditional)
      delegate :statement, to: :declaration
    end
end

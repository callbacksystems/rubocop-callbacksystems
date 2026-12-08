class RuboCop::Callbacksystems::ProjectIndex::Diagnostics
  extend RuboCop::Callbacksystems::ProjectIndex::Cache

  def initialize(project_index)
    @by_rule_name = {}
    @by_rule_name_and_uri = {}
    project_index.diagnostics.each { index(it) }
  end

  def any_named?(*rule_names)
    named(*rule_names).any?
  end

  def named(*rule_names)
    rule_names.flat_map { by_rule_name.fetch(it) { [] } }
  end

  def within_definitions?(definitions, named:)
    definitions.any? do |definition|
      outer = RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(definition.location)
      diagnostics_named_in(definition.location.uri, named).any? do |diagnostic|
        outer.covers?(RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(diagnostic.location))
      end
    end
  end

  private
    attr_reader :by_rule_name, :by_rule_name_and_uri

    def index(diagnostic)
      rule_name = diagnostic.rule.rule_name
      (by_rule_name[rule_name] ||= []) << diagnostic
      (by_rule_name_and_uri[[ rule_name, diagnostic.location.uri ]] ||= []) << diagnostic
    end

    def diagnostics_named_in(uri, rule_names)
      rule_names.flat_map { by_rule_name_and_uri.fetch([ it, uri ]) { [] } }
    end
end

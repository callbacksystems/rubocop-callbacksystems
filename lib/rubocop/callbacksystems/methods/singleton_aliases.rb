# Reads aliases installed in an owner's singleton method table.
class RuboCop::Callbacksystems::Methods::SingletonAliases
  include RuboCop::Callbacksystems::Helpers

  Site = Data.define(:name, :original, :statement)

  def initialize(owner, declarations: nil)
    @owner = owner
    @declarations = declarations
  end

  def direct
    statements.flat_map do |statement|
      if singleton_section?(statement)
        statements_in(statement.body).filter_map { alias_at(it, singleton_section: true) }
      else
        [ alias_at(statement, singleton_section: false) ].compact
      end
    end
  end

  def names_for(original, before:)
    pending = [ Site.new(original, nil, nil) ]
    seen = Set.new
    Set.new.tap do |names|
      until pending.empty?
        current = pending.pop
        names.add(current.name)
        possible_by_original.fetch(current.name, []).each do |site|
          if possibly_between?(site, after: current.statement, before:) && seen.add?(site)
            pending << site
          end
        end
      end
    end
  end

  private
    attr_reader :owner, :declarations

    def statements
      statements_in(owner.body)
    end

    def alias_at(statement, singleton_section:)
      arguments = if singleton_section
        method_alias_arguments_of(statement)
      elsif statement.call_type?
        method_alias_arguments_of(statement) { singleton_class_on_self?(it.resolved_receiver) }
      end
      if arguments
        name, original = arguments.map { literal_method_name_of(it) }
        Site.new(name, original, statement) if name && original
      end
    end

    def possible_by_original
      @possible_by_original ||= fragments.flat_map { possible_in(it) }.group_by(&:original)
    end

    def fragments
      declarations ? declarations.fragments_of(owner) : [ owner ]
    end

    def possible_in(fragment)
      statements_in(fragment.body).flat_map do |statement|
        scope = singleton_section?(statement) ? statement : fragment
        body = scope.equal?(fragment) ? statement : scope.body
        execution = RuboCop::Callbacksystems::Execution::Immediate.new(body)
        execution.nodes_of_type(:alias, :send, :csend).filter_map do |site|
          alias_at(site, singleton_section: scope.sclass_type?) if self_preserved_between?(site, boundary: scope)
        end
      end
    end

    def possibly_between?(site, after:, before:)
      possibly_before?(site.statement, before:) && (after.nil? || possibly_before?(after, before: site.statement))
    end

    def possibly_before?(statement, before:)
      if declarations
        declarations.precedes?(statement, later: before) != false
      else
        statement.source_range.end_pos <= before.source_range.begin_pos
      end
    end
end

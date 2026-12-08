require "test_helper"

class RuboCop::Cop::Callbacksystems::EagerLoadingScopeNamingTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::EagerLoadingScopeNaming

  test "reads effective scope operations, receivers and arguments through reflection" do
    offenses = assert_offense <<~RUBY, count: 2
      class Order < ActiveRecord::Base
        scope :buyers, -> { public_send(:preload, :buyers) }
        scope :with_products, -> { method(:where).call(active: true).public_send(:includes, :products) }
        scope :with_authors, -> { method(:preload).call(:authors) }
      end
    RUBY

    assert_includes offenses.first.message, "`with_buyers`"
    assert_includes offenses.last.message, "Separate eager loading"
  end

  test "reads an eager loading call inside a lambda written with the keyword" do
    assert_offense <<~RUBY
      class Article
        scope :recent, lambda { includes(:line_items) }
      end
    RUBY
  end

  test "reads an eager loading call naming an association as a string" do
    assert_offense <<~RUBY
      class Article
        scope :recent, -> { includes("line_items") }
      end
    RUBY
  end

  test "allows a scope whose body is neither a block nor a lambda" do
    assert_no_offense <<~RUBY
      class Article
        scope :published, where(published: true)
      end
    RUBY
  end

  test "allows an eager loading call that names no association" do
    assert_no_offense <<~RUBY
      class Article
        scope :recent, -> { includes }
      end
    RUBY
  end

  test "allows an eager loading call whose associations are resolved at runtime" do
    assert_no_offense <<~RUBY
      class Article
        scope :recent, -> { includes(eager_associations) }
      end
    RUBY
  end

  test "reads a scope written with lambda instead of an arrow" do
    assert_offense <<~RUBY
      class Article
        scope :recent_items, lambda { includes(:line_items) }
      end
    RUBY
  end

  test "registers offense for includes scope without with_ prefix" do
    assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :including_posts, -> { includes(:posts) }
      end
    RUBY
  end

  test "registers offense for preload scope without with_ prefix" do
    assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :load_comments, -> { preload(:comments) }
      end
    RUBY
  end

  test "registers offense for eager_load scope without with_ prefix" do
    assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :eager_profile, -> { eager_load(:profile) }
      end
    RUBY
  end

  test "allows with_ prefix for includes" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_posts, -> { includes(:posts) }
      end
    RUBY
  end

  test "allows with_ prefix for preload" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_comments, -> { preload(:comments) }
      end
    RUBY
  end

  test "allows with_ prefix for eager_load" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_profile, -> { eager_load(:profile) }
      end
    RUBY
  end

  test "allows scopes without eager loading" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        scope :active, -> { where(active: true) }
        scope :recent, -> { order(created_at: :desc) }
      end
    RUBY
  end

  test "reserves with prefix for eager loading rather than filtering" do
    offenses = assert_offense <<~RUBY, count: 1
      class User < ActiveRecord::Base
        scope :with_active, -> { where(active: true) }
      end
    RUBY

    assert_includes offenses.first.message, "Reserve `with_*` for eager loading scopes"
  end

  test "reserves with prefix for eager loading rather than query ordering and joins" do
    assert_offense <<~RUBY, count: 3
      class User < ActiveRecord::Base
        scope :with_recent, -> { order(created_at: :desc) }
        scope :with_posts, -> { joins(:posts) }
        scope :with_active, -> { self.where(active: true).order(:name).limit(10) }
      end
    RUBY
  end

  test "reserves with prefix when a parameterized scope only filters" do
    assert_offense <<~RUBY
      class User < ActiveRecord::Base
        scope :with_status, ->(status) { where(status:) }
      end
    RUBY
  end

  test "reserves with prefix when a scope only negates a where clause" do
    assert_offense <<~RUBY
      class User < ActiveRecord::Base
        scope :with_active, -> { where.not(blocked: true) }
      end
    RUBY
  end

  test "allows with prefix for custom negation methods" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_active, -> { self.not(blocked: true) }
        scope :with_ready, -> { query.not(blocked: true) }
        scope :with_recent, -> { where(active: true).not(blocked: true) }
      end
    RUBY
  end

  test "allows with prefix when a custom block builds the scope callable" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_active, query_for { where(active: true) }
      end
    RUBY
  end

  test "allows with prefix on a query scope declared without a known owner" do
    assert_no_offense "scope :with_active, -> { where(active: true) }"
  end

  test "reports with prefix when eager loading associations are dynamic" do
    assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_posts, -> { includes(association_names).where(active: true) }
      end
    RUBY
  end

  test "reports ordering even when a preload scope definition is elsewhere" do
    assert_offense <<~RUBY, count: 1
      class User < ApplicationRecord
        scope :with_recent_posts, -> { with_posts.order(created_at: :desc) }
        scope :with_profile, -> { profile_query }
        scope :with_active, -> { merge(active_query) }
        scope :with_posts, -> { where(active: true).merge(post_query) }
      end
    RUBY
  end

  test "allows with prefix when a query receiver is not known" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_recent, -> { Query.new.where(active: true) }
        scope :with_active, ->(relation) { relation.where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when eager loading comes from a default scope" do
    assert_offense <<~RUBY
      class User < ActiveRecord::Base
        default_scope { includes(:posts) }
        scope :with_active_posts, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when default scope is a singleton method" do
    assert_offense <<~RUBY
      class User < ActiveRecord::Base
        def self.default_scope
          includes(:posts)
        end

        scope :with_active_posts, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when default scope is inherited" do
    assert_offense <<~RUBY
      class Entry < ActiveRecord::Base
        default_scope { includes(:author) }
      end

      class Post < Entry
        scope :with_recent_author, -> { where(recent: true) }
      end
    RUBY
  end

  test "reports with prefix when default scope comes from a concern" do
    assert_offense <<~RUBY
      module Authored
        extend ActiveSupport::Concern
        included { default_scope { includes(:author) } }
      end

      class Post < ActiveRecord::Base
        include Authored
        scope :with_recent_author, -> { where(recent: true) }
      end
    RUBY
  end

  test "reports with prefix when an indexed ancestor defines default scope in another file" do
    sources = {
      "app/models/application_record.rb" => <<~RUBY
        class ApplicationRecord < ActiveRecord::Base
          default_scope { includes(:author) }
        end
      RUBY
    }

    assert_offense <<~RUBY, file: "app/models/post.rb", project_sources: sources
      class Post < ApplicationRecord
        scope :with_recent_author, -> { where(recent: true) }
      end
    RUBY
  end

  test "reports with prefix when an indexed concern defines default scope in another file" do
    sources = {
      "app/models/concerns/authored.rb" => <<~RUBY
        module Authored
          extend ActiveSupport::Concern
          included { default_scope { includes(:author) } }
        end
      RUBY
    }

    assert_offense <<~RUBY, file: "app/models/post.rb", project_sources: sources
      class Post < ActiveRecord::Base
        include Authored
        scope :with_recent_author, -> { where(recent: true) }
      end
    RUBY
  end

  test "reserves with prefix when an indexed Rails ancestor has no default scope" do
    sources = { "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base; end" }

    assert_offense <<~RUBY, file: "app/models/post.rb", project_sources: sources
      class Post < ApplicationRecord
        scope :with_active, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when an ancestor cannot be read without an index" do
    assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_active, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when a concern cannot be read without an index" do
    assert_offense <<~RUBY
      class User < ActiveRecord::Base
        include Authored
        scope :with_active, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when the receiving model of a concern is unknown" do
    assert_offense <<~RUBY
      module Authored
        scope :with_author, -> { where(author: true) }

        included do
          scope :with_active, -> { where(active: true) }
        end
      end
    RUBY
  end

  test "allows with prefix when evaluation changes the scope receiver inside a class" do
    assert_no_offense <<~RUBY
      class User < ActiveRecord::Base
        default_scope { includes(:posts) }
      end

      class Installer
        User.class_eval do
          scope :with_active_posts, -> { where(active: true) }
        end
      end
    RUBY
  end

  test "reserves with prefix when a class has no inherited defaults" do
    assert_offense <<~RUBY
      class User
        scope :with_active, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when a singleton section defines default scope" do
    assert_offense <<~RUBY
      class User < ActiveRecord::Base
        class << self
          def default_scope
            includes(:posts)
          end
        end

        scope :with_active_posts, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when an earlier reopening defines default scope without an index" do
    assert_offense <<~RUBY
      class User < ActiveRecord::Base
        default_scope { includes(:posts) }
      end

      class User
        scope :with_active_posts, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when a relative framework name is shadowed without an index" do
    assert_offense <<~RUBY
      module Tenant
        module ActiveRecord
          class Base
            default_scope { includes(:posts) }
          end
        end

        class User < ActiveRecord::Base
          scope :with_active_posts, -> { where(active: true) }
        end
      end
    RUBY
  end

  test "reserves with prefix when a namespaced class explicitly inherits the framework base" do
    assert_offense <<~RUBY
      module Tenant
        class User < ::ActiveRecord::Base
          scope :with_active, -> { where(active: true) }
        end
      end
    RUBY
  end

  test "reserves with prefix when a resolved concern has no default scope" do
    sources = {
      "app/models/concerns/authored.rb" => <<~RUBY
        module Authored
          extend ::ActiveSupport::Concern
          included { belongs_to :author }
        end
      RUBY
    }

    assert_offense <<~RUBY, file: "app/models/post.rb", project_sources: sources
      class Post < ActiveRecord::Base
        include Authored
        scope :with_active, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when an extended module defines default scope" do
    sources = {
      "app/models/concerns/authored.rb" => <<~RUBY
        module Authored
          def default_scope
            includes(:author)
          end
        end
      RUBY
    }

    assert_offense <<~RUBY, file: "app/models/post.rb", project_sources: sources
      class Post < ActiveRecord::Base
        extend Authored
        scope :with_recent_author, -> { where(recent: true) }
      end
    RUBY
  end

  test "reserves with prefix without borrowing defaults from a namespaced namesake" do
    sources = {
      "app/models/application_record.rb" => <<~RUBY
        module Tenant
          class ApplicationRecord < ActiveRecord::Base
            default_scope { includes(:author) }
          end
        end

        class ApplicationRecord < ActiveRecord::Base
        end
      RUBY
    }

    assert_offense <<~RUBY, file: "app/models/post.rb", project_sources: sources
      class Post < ApplicationRecord
        scope :with_active, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when a project index cannot resolve an ancestor" do
    assert_offense <<~RUBY, file: "app/models/post.rb", project_sources: {}
      class Post < MissingRecord
        scope :with_active, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when a project index cannot resolve a dynamic concern" do
    assert_offense <<~RUBY, file: "app/models/post.rb", project_sources: {}
      class Post < ActiveRecord::Base
        include configured_concern
        scope :with_active, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when a dynamic concern cannot be read without an index" do
    assert_offense <<~RUBY
      class Post < ActiveRecord::Base
        include configured_concern
        scope :with_active, -> { where(active: true) }
      end
    RUBY
  end

  test "reports with prefix when an indexed ancestor source disappears" do
    source = <<~RUBY
      class Post < ApplicationRecord
        scope :with_active, -> { where(active: true) }
      end
    RUBY
    project_index = project_index_for \
      DEFAULT_FILE => source,
      "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base; end"
    File.delete(project.path_of("app/models/application_record.rb"))
    investigation = CopTestCase::CopInvestigation.new \
      self.class.cop_class, source, project.path_of(DEFAULT_FILE), nil, project_index

    assert_equal 1, investigation.offenses.size
  end

  test "reports with prefix when an indexed ancestor source no longer matches its definition" do
    source = <<~RUBY
      class Post < ApplicationRecord
        scope :with_active, -> { where(active: true) }
      end
    RUBY
    project_index = project_index_for \
      DEFAULT_FILE => source,
      "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base; end"
    create_file "app/models/application_record.rb", "class ApplicationRecord < ActiveRecord::Base; default_scope; end"
    investigation = CopTestCase::CopInvestigation.new \
      self.class.cop_class, source, project.path_of(DEFAULT_FILE), nil, project_index

    assert_equal 1, investigation.offenses.size
  end

  test "reports with prefix when the index cannot resolve the scope owner" do
    source = <<~RUBY
      class Post < ActiveRecord::Base
        scope :with_active, -> { where(active: true) }
      end
    RUBY
    project_index = project_index_for("app/models/other.rb" => "class Other; end")
    create_file DEFAULT_FILE, source
    investigation = CopTestCase::CopInvestigation.new \
      self.class.cop_class, source, project.path_of(DEFAULT_FILE), nil, project_index

    assert_equal 1, investigation.offenses.size
  end

  test "reports with prefix when reflection leaves an external reopening uncertain" do
    sources = {
      "app/models/post_defaults.rb" => <<~RUBY
        class Post
          default_scope { includes(:author) }
        end

        Post.class_eval(configuration)
      RUBY
    }

    assert_offense <<~RUBY, file: "app/models/post.rb", project_sources: sources
      class Post < ActiveRecord::Base
        scope :with_active, -> { where(active: true) }
      end
    RUBY
  end

  test "still requires with prefix for explicit eager loading when an index is unreliable" do
    assert_offense <<~RUBY, file: "app/models/post.rb", project_sources: {}
      class Post < ActiveRecord::Base
        include configured_concern
        scope :loaded, -> { includes(:posts) }
      end
    RUBY
  end

  test "allows with prefix when a conditional query may eager load" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_posts, -> { ready? ? loaded_query : none }
      end
    RUBY
  end

  test "reads effects only from the branch selected by a known condition" do
    offenses = assert_offense <<~RUBY, count: 1
      class Document < ApplicationRecord
        belongs_to :folder

        scope :with_folder, -> do
          apply_filter = false
          if apply_filter
            includes(:folder).where(archived: false)
          else
            includes(:folder)
          end
        end

        scope :with_publication, -> { true ? where(published: true) : includes(:publication) }
      end
    RUBY

    assert_equal ":with_publication", offenses.first.highlighted_area.source
  end

  test "allows with prefix when a scope body dispatches dynamically" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_posts, -> { public_send(query_method) }
      end
    RUBY
  end

  test "does not infer eager loading from a callable supplied as a scope body" do
    assert_no_offense <<~RUBY
      class User < ActiveRecord::Base
        scope :with_posts, configured_query
        scope :with_profile, -> { configured_query }
      end
    RUBY
  end

  test "handles chained scope with eager loading" do
    assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :active_with_posts, -> { where(active: true).includes(:posts) }
      end
    RUBY
  end

  test "handles safely navigated eager loading" do
    assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :active_posts, -> { current_scope&.includes(:posts) }
      end
    RUBY
  end

  test "ignores eager loading hidden in a nested deferred callable" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        scope :active, -> { proc { includes(:posts) } }
      end
    RUBY
  end

  test "allows conditional and unconditional early returns of eager loaded relations" do
    assert_no_offense <<~RUBY
      class Post < ApplicationRecord
        scope :with_comments, ->(enabled) do
          return preload(:comments) if enabled
          all
        end

        scope :with_authors, lambda {
          -> { return where(public: true) }
          return preload(:authors)
          where(public: false)
        }

        scope :with_tags, ->(enabled) do
          return preload(:tags) if enabled
        end
      end
    RUBY
  end

  test "reports query changes from reachable return and fallthrough paths" do
    offenses = assert_offense <<~RUBY, count: 3
      class Post < ApplicationRecord
        scope :with_comments, ->(enabled) do
          if enabled
            return preload(:comments)
          else
            where(public: true)
          end
        end

        scope :with_authors, ->(enabled) do
          return where(public: true) if enabled
          preload(:authors)
        end

        scope :with_tags, -> do
          return preload(:tags) if false
          all
        end
      end
    RUBY

    assert_includes offenses.first.message, "Separate eager loading from filtering"
    assert_includes offenses.second.message, "Separate eager loading from filtering"
    assert_includes offenses.third.message, "Reserve `with_*`"
  end

  test "only reads the return value that reaches the caller" do
    source = <<~RUBY
      class Post < ApplicationRecord
        scope :with_comments, -> do
          begin
            return where(public: true)
          ensure
            return preload(:comments)
          end
        end

        scope :with_tags, -> do
          begin
          ensure
            return preload(:tags)
          end
        end

        scope :with_lines, -> do
          begin
            return preload(:lines)
          ensure
          end
        end

        scope :opaque, -> { return preload(:authors), :sentinel }
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("return preload(:tags)", "return"), count: 1
  end

  test "reads next from both scope types and ignores exits targeting an inner block" do
    offenses = assert_offense <<~RUBY, count: 1
      class Post < ApplicationRecord
        scope :with_comments, ->(enabled) do
          next preload(:comments) if enabled
          all
        end

        scope :with_authors, proc { |enabled|
          next preload(:authors) if enabled
          all
        }

        scope :with_lines, proc {
          next preload(:lines)
          limit(1)
        }

        scope :with_tags, -> do
          [1].each { next preload(:tags) }
          limit(1)
        end

        scope :ordinary, -> { [1].each { next preload(:comments) } }
      end
    RUBY

    assert_equal ":with_tags", offenses.first.highlighted_area.source
  end

  test "reads the protected expression if ensure does not exit the scope" do
    offenses = assert_offense <<~RUBY, count: 1
      class Post < ApplicationRecord
        scope :with_comments, ->(enabled) do
          begin
            limit(1)
          ensure
            return preload(:comments) if enabled
          end
        end

        scope :with_tags, proc { |enabled|
          begin
            next limit(1)
          ensure
            next preload(:tags)
          end
        }
      end
    RUBY

    assert_equal ":with_comments", offenses.first.highlighted_area.source
  end

  test "allows eager loading when the ensure at an invoked proc replaces its return" do
    assert_no_offense <<~RUBY
      class Post < ApplicationRecord
        scope :with_comments, -> do
          step = proc { return limit(1) }
          begin
            step.call
          ensure
            return preload(:comments)
          end
        end

        scope :with_reviews, -> do
          begin
            preload(:reviews)
          ensure
            limit(1)
          end
        end
      end
    RUBY
  end

  test "reads both explicit and implicit relation results from case and rescue arms" do
    offenses = assert_offense <<~RUBY, count: 4
      class Post < ApplicationRecord
        scope :with_comments, ->(kind) do
          case kind
          when :reading
            return preload(:comments)
          else
            limit(1)
          end
        end

        scope :with_authors, ->(enabled) do
          raise ArgumentError if enabled
          limit(1)
        rescue ArgumentError
          return preload(:authors)
        end

        scope :with_lines, ->(kind) do
          case kind
          in [:reading]
            return preload(:lines)
          else
            limit(1)
          end
        end

        scope :with_tags, -> do
          begin
            lookup
          rescue ArgumentError
            return preload(:tags)
          else
            limit(1)
          end
        end
      end
    RUBY

    assert_equal %w[ :with_comments :with_authors :with_lines :with_tags ], offenses.map { it.highlighted_area.source }
  end

  test "uses only the reachable results of literal cases and protected else branches" do
    assert_no_offense <<~RUBY
      class Post < ApplicationRecord
        scope :with_comments, -> do
          case :reading
          when :listing
            return limit(1)
          when :reading
            return preload(:comments)
          else
            lookup
            return limit(2)
          end
        end

        scope :with_lines, -> do
          case
          when false
            limit(1)
          when ready?, true
            preload(:lines)
          else
            limit(2)
          end
        end

        scope :with_authors, -> do
          begin
            return preload(:authors)
          rescue ArgumentError
            nil
          else
            limit(1)
          end
        end
      end
    RUBY
  end

  test "only reads exits that reach the scope caller" do
    assert_no_offense <<~RUBY
      class Post < ApplicationRecord
        scope :with_posts, -> do
          return (begin
            return preload(:posts)
            limit(1)
          end)
        end

        scope :with_authors, -> do
          proc { return preload(:authors) }.call
          all
        end

        scope :with_comments, -> do
          while false
            return limit(1)
          end
          preload(:comments)
        end

        scope :with_tags, -> do
          [1].lazy.map { return limit(1) }
          preload(:tags)
        end
      end
    RUBY
  end

  test "uses the scope value from an ensure exit when it replaces a pending return" do
    assert_no_offense <<~RUBY
      class Post < ApplicationRecord
        scope :with_comments, -> do
          begin
            return limit(1)
          ensure
            return preload(:comments)
          end
        end

        scope :with_authors, -> do
          begin
            proc { return limit(1) }.call
          ensure
            next preload(:authors)
          end
        end
      end
    RUBY
  end

  test "uses the same local condition for a scope return and its replacement in ensure" do
    source = <<~RUBY
      class Post < ApplicationRecord
        scope :with_posts, ->(enabled) do
          begin
            return limit(1) if enabled
            preload(:posts)
          ensure
            return preload(:posts) if enabled
          end
        end
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.gsub("if enabled", "unless enabled")
    assert_offense source.sub("ensure", "ensure\n      enabled = false"), count: 1
  end

  test "lets a redo in ensure cancel the scope return it interrupts" do
    assert_no_offense <<~RUBY
      class Post < ApplicationRecord
        scope :with_posts, ->(enabled) do
          begin
            return limit(1) if enabled
            preload(:posts)
          ensure
            if enabled
              enabled = false
              redo
            end
          end
        end
      end
    RUBY
  end

  test "lets a rescued Kernel exception in ensure cancel the scope return" do
    assert_no_offense <<~RUBY
      class Post < ApplicationRecord
        scope :with_posts, -> do
          begin
            return limit(1)
          ensure
            raise ActiveRecord::RecordNotFound
          end
        rescue ActiveRecord::RecordNotFound
          preload(:posts)
        end
      end
    RUBY
  end

  test "ignores an implicit result of a protected expression when ensure raises" do
    source = <<~RUBY
      class Post < ApplicationRecord
        scope :with_posts, ->(enabled) do
          begin
            limit(1)
          ensure
            raise ActiveRecord::RecordNotFound
          end
        rescue ActiveRecord::RecordNotFound
          preload(:posts)
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("raise ActiveRecord::RecordNotFound", "raise ActiveRecord::RecordNotFound if enabled")
  end

  test "skips rescue else when ensure prevents the protected expression from completing" do
    assert_no_offense <<~RUBY
      class Post < ApplicationRecord
        scope :with_posts, ->(enabled) do
          next preload(:posts) if enabled

          begin
            limit(1)
          ensure
            raise ActiveRecord::RecordNotFound
          end
        rescue ActiveRecord::RecordNotFound
          preload(:posts)
        else
          limit(2)
        end
      end
    RUBY
  end

  test "recognizes the condition captured by a callable in ensure" do
    assert_no_offense <<~RUBY
      class Post < ApplicationRecord
        scope :with_posts, ->(enabled) do
          begin
            return limit(1) if enabled
            preload(:posts)
          ensure
            proc { return preload(:posts) if enabled }.call
          end
        end
      end
    RUBY
  end

  test "reports with_ prefix in chained scope" do
    assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_active_posts, -> { where(active: true).includes(:posts) }
      end
    RUBY
  end

  test "registers offense for scope containing controller action show" do
    offenses = assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_show_data, -> { includes(:profile) }
      end
    RUBY

    assert offenses.any? { it.message.include?("controller action `show`") }
  end

  test "registers offense for scope containing controller action index" do
    offenses = assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_index_items, -> { includes(:items) }
      end
    RUBY

    assert offenses.any? { it.message.include?("controller action `index`") }
  end

  test "registers offense for scope containing generic term associations" do
    offenses = assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_associations, -> { includes(:posts) }
      end
    RUBY

    assert offenses.any? { it.message.include?("generic term `associations`") }
  end

  test "registers offense for scope containing generic term relations" do
    offenses = assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_relations, -> { includes(:comments) }
      end
    RUBY

    assert offenses.any? { it.message.include?("generic term `relations`") }
  end

  test "keeps every naming problem in the offense for one scope name" do
    offenses = assert_offense <<~RUBY, count: 1
      class User < ApplicationRecord
        scope :show_associations, -> { includes(:posts) }
      end
    RUBY

    assert offenses.any? { it.message.include?("`with_*` convention") }
    assert offenses.any? { it.message.include?("controller action `show`") }
    assert offenses.any? { it.message.include?("generic term `associations`") }
  end

  test "allows descriptive eager loading scope names" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        scope :with_posts, -> { includes(:posts) }
        scope :with_recent_comments, -> { includes(:comments) }
        scope :with_line_items, -> { includes(:line_items) }
        scope :with_reviews, proc { preload(:reviews) }
      end
    RUBY
  end

  test "allows a scope with an empty body" do
    assert_no_offense <<~RUBY, file: "app/models/post.rb"
      class Post < ApplicationRecord
        scope :recent, -> { }
      end
    RUBY
  end

  test "suggests a valid name for a nested association hash" do
    offenses = assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :loaded, -> { includes(posts: :comments) }
      end
    RUBY

    assert_includes offenses.first.message, "`with_posts`"
  end

  test "names every top-level eager loaded association" do
    offenses = assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :loaded, -> { includes(:profile, posts: :comments) }
      end
    RUBY

    assert_includes offenses.first.message, "`with_profile_and_posts`"
  end

  test "names eager loaded associations supplied in arrays" do
    offenses = assert_offense <<~RUBY, count: 3
      class User < ApplicationRecord
        scope :loaded_posts, -> { includes([:posts]) }
        scope :loaded_comments, -> { preload([:comments]) }
        scope :loaded_profile, -> { eager_load([:profile]) }
      end
    RUBY

    assert_includes offenses.first.message, "`with_posts`"
  end

  test "names nested association arrays without promoting nested hash values" do
    offenses = assert_offense <<~RUBY
      class User < ApplicationRecord
        scope :loaded, -> { includes([[:profile], { posts: [:comments, :author] }, "account"]) }
      end
    RUBY

    assert_includes offenses.first.message, "`with_profile_and_posts_and_account`"
  end

  test "association names can be enumerated without an immediate block" do
    argument = RuboCop::ProcessedSource.new(":posts", RUBY_VERSION.to_f).ast
    names = RuboCop::Cop::Callbacksystems::EagerLoadingScopeNaming::AssociationNames.new(argument)

    assert_equal [ "posts" ], names.each.to_a
  end

  test "reports filtering ordering and projections mixed with eager loading" do
    assert_offense <<~RUBY, count: 5
      class Post < ApplicationRecord
        scope :with_authors, -> { preload(:author) }
        scope :with_ordered_authors, -> { with_authors.order(:id) }
        scope :with_visible_authors, -> { preload(:author).where(visible: true) }
        scope :with_projected_authors, -> { select(:id).includes(:author) }
        scope :with_conditional, -> { where(active: true) if ready? }
        scope :with_filter, -> { where.not(owner_id: nil).or(where(active: true)) }
      end
    RUBY
  end

  test "allows pure same model composition and safely skips cycles and opaque receivers" do
    assert_no_offense <<~RUBY
      class Post < ApplicationRecord
        scope :with_authors, -> { preload(:author) }
        scope :with_authors_and_tags, -> { with_authors.eager_load(:tags) }
        scope :with_cyclic, -> { with_cyclic }
        scope :with_dynamic, -> { builder.where(active: true) }
      end
    RUBY
  end

  test "does not count queries inside a filter argument or discarded relation" do
    assert_offense <<~RUBY, count: 2
      class Post < ApplicationRecord
        scope :with_comments, -> { where(id: Comment.includes(:post).select(:post_id)) }
        scope :with_discarded, -> {
          includes(:author)
          where(active: true)
        }
      end
    RUBY
  end

  test "rejects a known no op relation and a nil returning filter branch" do
    assert_offense <<~RUBY, count: 6
      class Post < ApplicationRecord
        scope :with_nothing, -> { all }
        scope :with_requested, ->(status) { status ? where(status:) : nil }
        scope :with_self, -> { self }
        scope :with_nil, -> { nil }
        scope :with_false, -> { false }
        scope :with_empty, -> {}
      end
    RUBY
  end

  test "reports a filter merged from a model and accepts merges without proven query changes" do
    sources = { "app/models/post.rb" => "class Post < ApplicationRecord; end" }
    offenses = assert_offense <<~RUBY, count: 1, project_sources: sources
      class Catalog
        def self.where(...) = Post.all
      end

      class User < ApplicationRecord
        has_many :posts
        scope :with_filtered_posts, -> { includes(:posts).merge(Post.where(published: true)) }
        scope :with_posts, -> { includes(:posts).merge(Post.all) }
        scope :with_catalog_posts, -> { includes(:posts).merge(Catalog.where(published: true)) }
      end
    RUBY

    assert_equal ":with_filtered_posts", offenses.first.highlighted_area.source
    assert_includes offenses.first.message, "Separate eager loading from filtering"
  end

  test "does not use local scope definitions for another model" do
    sources = { "app/models/account.rb" => "class Account < ApplicationRecord; scope :visible, -> { all }; end" }
    offenses = assert_offense <<~RUBY, count: 1, project_sources: sources
      class Post < ApplicationRecord
        scope :visible, -> { where(hidden: false) }
        scope :with_comments, -> { preload(:comments).merge(Account.visible) }
        scope :with_lines, -> do
          source = Account.all
          preload(:lines).merge(source.visible)
        end
        scope :with_suppliers, -> { preload(:suppliers).merge(Account.unscoped.visible) }
        scope :with_authors, -> { preload(:authors).merge(Post.visible) }
      end

      module RecentContent
        extend ActiveSupport::Concern

        included do
          scope :visible, -> { where(hidden: false) }
          scope :with_comments, -> { preload(:comments).merge(Account.visible) }
        end
      end
    RUBY

    assert_equal ":with_authors", offenses.first.highlighted_area.source
  end

  test "unscoped on the right of merge does not remove receiver filters" do
    offenses = assert_offense <<~RUBY, count: 3
      class Post < ApplicationRecord
        default_scope { where(published: true) }

        scope :with_comments, -> { rewhere(published: false).or(all.merge(unscoped)).preload(:comments) }
        scope :with_authors, -> { preload(:authors).merge(unscoped) }
        scope :with_tags, -> { where(visible: true).or(unscoped.merge(unscoped)).preload(:tags) }
        scope :with_lines, -> { rewhere(published: false).or(unscoped.merge(all)).preload(:lines) }
      end
    RUBY

    assert_equal %w[ :with_comments :with_tags :with_lines ], offenses.map { it.highlighted_area.source }
  end

  test "merges foreign preloads through the association of the receiving model" do
    offenses = assert_offense <<~RUBY, count: 2
      class Account < ActiveRecord::Base; end

      class Unrelated < ActiveRecord::Base
        scope :available, -> { all.merge(Account.preload(:profile)) }
      end

      class Rooted < ActiveRecord::Base
        belongs_to :author, class_name: "::Account"
        scope :available, -> { all.merge(Account.preload(:profile)) }
      end

      class Post < ActiveRecord::Base
        belongs_to :author, class_name: "Account"
        scope :loaded_author, -> { all.merge(Account.preload(:profile)) }
        scope :loaded_account, -> { Account.all.merge(Account.preload(:profile)) }
      end

      module AccountScopes
        extend ActiveSupport::Concern

        included do
          scope :loaded_profiles, -> { all.merge(Account.preload(:profile)) }
        end
      end
    RUBY

    assert_includes offenses.first.message, "with_author"
    assert_includes offenses.last.message, "with_profile"
  end

  test "keeps the filter when an included hook can register a default scope" do
    sources = { "app/models/visibility.rb" => <<~RUBY }
      module Visibility
        def self.included(model)
          model.class_eval { default_scope { where(published: true) } }
        end
      end
    RUBY

    assert_offense <<~RUBY, count: 1, project_sources: sources
      class Post < ActiveRecord::Base
        include Visibility
        scope :with_comments, -> { rewhere(published: false).or(all.merge(unscoped)).preload(:comments) }
      end
    RUBY
  end

  test "keeps the filter when a conditionally included concern can register a default scope" do
    sources = { "app/models/published_visibility.rb" => <<~RUBY }
      module PublishedVisibility
        extend ActiveSupport::Concern
        included { default_scope { where(published: true) } }
      end
    RUBY

    assert_offense <<~RUBY, count: 1, project_sources: sources
      class Post < ActiveRecord::Base
        include PublishedVisibility if ENV["PUBLISHED_ONLY"]
        scope :with_comments, -> { rewhere(published: false).or(all.merge(unscoped)).preload(:comments) }
      end
    RUBY
  end

  test "keeps the filter when a concern hook includes another concern with a default scope" do
    assert_offense <<~RUBY, count: 1
      module Visibility
        extend ActiveSupport::Concern
        included { default_scope { where(published: true) } }
      end

      module Publishing
        extend ActiveSupport::Concern
        included { include Visibility }
      end

      class Post < ActiveRecord::Base
        include Publishing
        scope :with_comments, -> { rewhere(published: false).or(all.merge(unscoped)).preload(:comments) }
      end
    RUBY
  end

  test "recognizes an unrestricted merge when the model has no default scope" do
    assert_no_offense <<~RUBY
      class Post < ActiveRecord::Base
        scope :with_comments, -> { where("visible = FALSE").or(all.merge(unscoped)).preload(:comments) }
      end
    RUBY
  end

  test "keeps disjunction filters that can change the caller's relation" do
    offenses = assert_offense <<~RUBY, count: 5
      class Post < ActiveRecord::Base
        scope :with_comments, -> { rewhere(published: false).or(all.merge(unscoped)).preload(:comments) }
        scope :with_authors, -> { invert_where.or(all).preload(:authors) }
        scope :with_buyers, -> { where(active: true).or(except(:where)).preload(:buyers) }
        scope :with_sellers, -> { merge(where(active: false)).or(all).preload(:sellers) }
        scope :with_tags, -> { all.or(rewhere(published: false)).or(all).preload(:tags) }
      end
    RUBY

    assert_equal %w[ :with_comments :with_authors :with_buyers :with_sellers :with_tags ],
      offenses.map { it.highlighted_area.source }
  end

  test "reads filters and eager loading options from literal merge hashes" do
    offenses = assert_offense <<~RUBY, count: 3
      class Order < ApplicationRecord
        scope :with_filtered_lines, -> { includes(:lines).merge(where: "archived = FALSE") }
        scope :with_active, -> { merge(where: { active: true }) }
        scope :loading_lines, -> { merge(preload: [ :lines ]) }
        scope :with_lines, -> { merge(includes: :lines) }
        scope :with_dynamic_lines, ->(options) { merge(**options) }
      end
    RUBY

    assert_equal %w[ :with_filtered_lines :with_active :loading_lines ], offenses.map { it.highlighted_area.source }
    assert_includes offenses.last.message, "with_lines"
  end

  test "reads local merge options through aliases and leaves reassigned options uncertain" do
    offenses = assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord
        scope :with_filtered_lines, -> do
          options = { where: "archived = FALSE" }
          filters = options
          includes(:lines).merge(filters)
        end

        scope :with_lines, -> do
          options = { preload: :lines }
          merge(options)
        end

        scope :with_conditional_lines, ->(archived) do
          options = archived ? ({ where: "archived = TRUE" }) : { preload: :lines }
          includes(:lines).merge(options)
        end

        scope :with_dynamic_lines, ->(overrides) do
          options = { where: "archived = FALSE" }
          options = overrides if overrides
          includes(:lines).merge(options)
        end
      end
    RUBY

    assert_equal %w[ :with_filtered_lines :with_conditional_lines ], offenses.map { it.highlighted_area.source }
    assert offenses.all? { it.message.include?("Separate eager loading from filtering") }
  end

  test "does not infer eager loading from a merge on an unknown receiver" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord
        scope :with_external_lines, ->(source) { source.merge(includes: :lines) }
      end
    RUBY
  end

  test "leaves merge options uncertain after mutation or escape" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord
        scope :with_lines, -> do
          options = { where: "archived = FALSE" }
          options.delete(:where)
          options[:includes] = :lines
          merge(options)
        end

        scope :with_archived_lines, -> do
          options = { where: "archived = FALSE" }
          filters = options
          options.delete(:where)
          options[:includes] = :lines
          merge(filters)
        end

        scope :with_visible_lines, -> do
          options = { where: "archived = FALSE" }
          filters = options
          configure_loading(filters)
          merge(options)
        end
      end
    RUBY
  end

  test "discards only the eager loading removed from the returned relation" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord
        scope :with_lines, -> { includes(:lines) }
        scope :active, -> { with_lines.except(:includes).where(active: true) }
        scope :archived, -> { merge(preload: :lines).unscope(:preload).where(archived: true) }
        scope :reopened, -> { with_lines.unscope(:includes, where: :archived).where(reopened: true) }
        scope :with_supplier, -> { with_lines.preload(:supplier).except(:includes) }
        scope :with_dynamic, ->(component) { with_lines.except(component).where(active: true) }
      end
    RUBY
  end

  test "only and except remove caller components across named scopes and merge hashes" do
    offenses = assert_offense <<~RUBY, count: 4
      class Order < ApplicationRecord
        scope :with_lines, -> { includes(:lines) }
        scope :active, -> { with_lines.only(:where).where(active: true) }
        scope :with_buyers, -> { where(active: true).except(:where).preload(:buyers) }
        scope :with_suppliers, -> { merge(where: { active: true }).except(:where).eager_load(:suppliers) }
        scope :with_reviews, -> { where.not(hidden: true).only(:includes).includes(:reviews) }
        scope :with_receipts, -> { reverse_order.only(:includes).includes(:receipts) }
      end
    RUBY

    assert_equal %w[ :with_buyers :with_suppliers :with_reviews :with_receipts ],
      offenses.map { it.highlighted_area.source }
  end

  test "detects selection changes with no filter or order specified in the scope itself" do
    offenses = assert_offense <<~RUBY, count: 2
      class Order < ActiveRecord::Base
        scope :with_buyers, -> { except(:where).preload(:buyers) }
        scope :with_reviewers, -> { only(:where).preload(:reviewers) }
      end
    RUBY

    assert_equal %w[ :with_buyers :with_reviewers ], offenses.map { it.highlighted_area.source }
  end

  test "allows changes to eager loading values and ignores selections that do not transfer in merge" do
    assert_no_offense <<~RUBY
      class Order < ActiveRecord::Base
        scope :with_buyers, -> { except(:includes).preload(:buyers) }
        scope :with_reviewers, -> { preload(:reviewers).merge(all.except(:where, :order)) }
      end
    RUBY
  end

  test "only and except retain other query components and completed operations" do
    assert_offense <<~RUBY, count: 3
      class Order < ApplicationRecord
        scope :with_orders, -> { where(active: true).order(:id).except(:where).preload(:orders) }
        scope :with_details, -> { where(active: true).preload(:details).only(:where, :preload) }
        scope :with_buyers, -> { preload(:buyers).load.only(:preload) }
      end
    RUBY
  end

  test "applies relation and hash unscopes to the receiving relation when merging" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord
        scope :with_lines, -> { includes(:lines) }
        scope :active, -> { with_lines.merge(unscope(:includes)).where(active: true) }
        scope :archived, -> { with_lines.merge(unscope: :includes).where(archived: true) }
        scope :returned, ->(ready) { with_lines.merge(ready ? unscope(:includes) : unscope(:includes, :preload)) }
        scope :placed, -> { with_lines.preload(:buyers).merge(unscope: %i[ includes preload ]).where(placed: true) }
      end
    RUBY
  end

  test "retains applied unscopes after discarding their merge metadata" do
    offenses = assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord
        scope :with_dynamic, ->(component) { merge(unscope: component) }
        scope :with_lines, -> do
          left_joins(:buyer).unscope(:left_joins).except(:unscope).includes(:lines)
        end
        scope :with_buyers, -> { unscope(:where).except(:unscope).preload(:buyers) }
      end
    RUBY

    assert_equal %w[ :with_lines :with_buyers ], offenses.map { it.highlighted_area.source }
  end

  test "distinguishes removing caller filters from eager loading after a dynamic send" do
    assert_offense <<~RUBY, count: 1
      class Order < ApplicationRecord
        scope :with_buyers, ->(query) { send(query).unscope(:where).preload(:buyers) }
      end
    RUBY
  end

  test "keeps eager loading from the incoming relation after a merge removes the receiver's loading" do
    offenses = assert_offense <<~RUBY, count: 1
      class Order < ApplicationRecord
        scope :buyers, -> { includes(:lines).merge(unscope(:includes).includes(:buyers)) }
      end
    RUBY

    assert_includes offenses.first.message, "with_buyers"
  end

  test "keeps possible eager loading when only one merge branch removes it" do
    assert_offense <<~RUBY, count: 1
      class Order < ApplicationRecord
        scope :with_lines, -> { includes(:lines) }
        scope :active, ->(ready) { with_lines.merge(ready ? unscope(:includes) : all).where(active: true) }
      end
    RUBY
  end

  test "keeps eager loading when the incoming relation has already discarded its unscope" do
    assert_offense <<~RUBY, count: 1
      class Order < ApplicationRecord
        scope :active, -> { includes(:lines).merge(unscope(:includes).except(:unscope)).where(active: true) }
      end
    RUBY
  end

  test "detects removal of caller filters after combining clauses with and or" do
    assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord
        scope :with_buyers, -> { where(active: true).or(where(public: true)).except(:where).preload(:buyers) }
        scope :with_lines, -> { where(active: true).and(where(public: true)).only(:includes).includes(:lines) }
      end
    RUBY
  end

  test "follows the right relation when or is called on none" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord
        scope :closed, -> { none }
        scope :with_buyers, -> { none.or(preload(:buyers)) }
        scope :with_lines, -> { closed.or(includes(:lines)) }
      end
    RUBY
  end

  test "reports disjunctions that drop caller constraints when one operand is unscoped" do
    assert_offense <<~RUBY, count: 3
      class Order < ApplicationRecord
        scope :with_lines, -> { where(active: true).or(unscoped).includes(:lines) }
        scope :with_buyers, ->(ready) do
          unrestricted = ready ? unscoped : unscoped.all
          where(active: true).or(unrestricted).preload(:buyers)
        end
        scope :with_suppliers, -> { all.or(unscoped).preload(:suppliers) }
      end
    RUBY
  end

  test "conjunction keeps caller filters present on either operand" do
    assert_no_offense <<~RUBY
      class Order < ActiveRecord::Base
        scope :with_buyers, -> { all.and(except(:where)).preload(:buyers) }
        scope :with_suppliers, -> { except(:where).and(all).preload(:suppliers) }
      end
    RUBY
  end

  test "checks a scope declared with a callable stored in a local variable" do
    offenses = assert_offense <<~RUBY, count: 1
      class Order < ActiveRecord::Base
        loader = -> { preload(:buyers) }
        scope :buyers, loader
        scope :with_buyers, loader
      end
    RUBY

    assert_equal ":buyers", offenses.first.highlighted_area.source
  end

  test "compound scopes preserve the active relation even when a default scope exists" do
    assert_no_offense <<~RUBY
      class Order < ActiveRecord::Base
        default_scope { where("site_id = 7") }
        scope :with_buyers, -> { except(:where).and(all).preload(:buyers) }
        scope :with_suppliers, -> { where("published = FALSE").or(all).preload(:suppliers) }
        scope :with_authors, -> { where("published = FALSE").and(unscoped).or(all).preload(:authors) }
      end
    RUBY
  end

  test "conjunction reports a removed filter when both operands remove it" do
    assert_offense <<~RUBY, count: 1
      class Order < ActiveRecord::Base
        scope :with_buyers, -> { except(:where).and(except(:where)).preload(:buyers) }
      end
    RUBY
  end

  test "retains filters in a conjunction and when the right operand can still restrict the relation" do
    assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord
        scope :with_lines, -> { where(active: true).and(unscoped).includes(:lines) }
        scope :with_buyers, ->(ready) do
          visible = ready ? unscoped : where(public: true)
          where(active: true).or(visible).preload(:buyers)
        end
      end
    RUBY
  end

  test "reports filters only when eager loading remains after removing a relation component" do
    offenses = assert_offense <<~RUBY, count: 3
      class Order < ApplicationRecord
        scope :with_lines, -> { includes(:lines) }
        scope :with_active, -> { with_lines.except(:includes).where(active: true) }
        scope :with_supplier, -> { includes(:lines).preload(:supplier).unscope(:includes, :where) }
        scope :with_reset_lines, -> { with_lines.unscope(where: :active) }
      end
    RUBY

    assert_match(/Reserve/, offenses.first.message)
    assert offenses.drop(1).all? { it.message.include?("Separate eager loading") }
  end

  test "follows an assigned relation and keeps unknown local receivers uncertain" do
    offenses = assert_offense <<~RUBY, count: 2
      class Post < ApplicationRecord
        scope :with_ordered_comments, -> {
          relation = preload(:comments)
          relation.order(:id)
        }
        scope :load_comments, -> {
          relation = preload(:comments)
          relation
        }
        scope :with_unknown, ->(relation) { relation.where(active: true) }
        scope :with_dynamic_filter, ->(relation) { relation.named_filter }
      end
    RUBY

    assert_includes offenses.first.message, "Separate eager loading"
    assert_includes offenses.last.message, "`with_comments`"
  end

  test "finds scopes declared with string names when composing scope calls" do
    offenses = assert_offense <<~RUBY, count: 2
      class Post < ApplicationRecord
        scope "with_comments", -> { preload(:comments) }
        scope :load_comments, -> { with_comments }
        self&.scope "with_featured", -> { where(featured: true) }
      end
    RUBY

    assert_includes offenses.first.message, "`with_comments`"
    assert_equal '"with_featured"', offenses.last.highlighted_area.source
  end
  test "reports materialization block filtering and explicit self scope declarations" do
    assert_offense <<~RUBY, count: 3
      class Post < ApplicationRecord
        scope :with_records, -> { preload(:author).to_a }
        scope :with_filtered, -> { preload(:author).select(&:featured?) }
        self.scope :with_featured, -> { where(featured: true) }
      end
    RUBY
  end

  test "reports CTEs and Rails query modifiers combined with eager loading" do
    assert_offense <<~RUBY, count: 6
      class Post < ApplicationRecord
        scope :with_visible, -> { with(visible: where(published: true)) }
        scope :with_posts, -> { preload(:author).with_recursive(tree: [ roots, children ]) }
        scope :with_authors, -> { preload(:author).in_order_of(:priority, [1, 2]) }
        scope :with_comments, -> { preload(:comments).load_async }
        scope :with_topic, -> { preload(:topic).update_all(featured: true) }
        scope :with_content, -> { preload(:content).to_sql }
      end
    RUBY
  end
  test "leaves dynamic names and other receivers outside the scope naming policy" do
    assert_no_offense <<~RUBY
      class Post < ApplicationRecord
        scope scope_name, -> { where(featured: true) }
        another.scope :with_featured, -> { where(featured: true) }
        scope
      end
    RUBY
  end
end

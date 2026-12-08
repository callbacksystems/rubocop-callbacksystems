require "prism"

# A correction run on a corrector of its own, so what it would do to the source can be read before it is offered.
class RuboCop::Callbacksystems::Autocorrection::Rehearsal
  delegate :empty?, :as_replacements, to: :corrector

  def initialize(correction, processed_source)
    @correction = correction
    @processed_source = processed_source
  end

  def parses?
    parsed_rewrite.success?
  end

  def keeps_comments?
    comment_counts.all? { |text, count| rewritten_comment_counts.fetch(text, 0) >= count }
  end

  private
    attr_reader :correction, :processed_source

    def parsed_rewrite
      @parsed_rewrite ||= Prism.parse \
        corrector.rewrite,
        filepath: processed_source.path,
        version: processed_source.ruby_version.to_s
    end

    def corrector
      @corrector ||= RuboCop::Cop::Corrector.new(processed_source).tap { correction.call(it) }
    end

    def comment_counts
      @comment_counts ||= processed_source.comments.map(&:text).tally
    end

    def rewritten_comment_counts
      @rewritten_comment_counts ||= parsed_rewrite.comments.map { it.location.slice }.tally
    end
end

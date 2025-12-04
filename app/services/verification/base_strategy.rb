class Verification::BaseStrategy
  def initialize(task_context)
    @task_context = task_context
    @goal = task_context.goal
    @goal_analysis = task_context.goal_analysis
  end

  def verify(current_url:, page_content:, recent_steps:)
    raise NotImplementedError, "Subclasses must implement #verify"
  end

  protected

  def goal_achieved?(current_url, page_content, recent_steps)
    check_success_criteria(current_url, page_content, recent_steps)
  end

  def check_success_criteria(current_url, page_content, recent_steps)
    criteria = @task_context.success_criteria
    return false if criteria.empty?

    page_lower = page_content.downcase
    url_lower = current_url.downcase

    criteria.all? do |criterion|
      criterion_lower = criterion.downcase
      page_lower.include?(criterion_lower) || url_lower.include?(criterion_lower)
    end
  end

  def check_key_phrases(page_content)
    phrases = @task_context.key_phrases
    return true if phrases.empty?

    page_lower = page_content.downcase
    phrases.any? { |phrase| page_lower.include?(phrase.downcase) }
  end

  def check_completion_signals(current_url, page_content, recent_steps)
    signals = @task_context.completion_signals
    return true if signals.empty?

    signals.any? do |signal|
      case signal.downcase
      when /url change/
        recent_steps.any? { |s| s[:url_after] != s[:url_before] }
      when /query param/, /query parameter/
        current_url.include?("?")
      when /success message/
        page_content.downcase.match?(/success|added|completed|done|thank you/i)
      when /confirmation/
        page_content.downcase.match?(/confirm|success|thank you|order/i)
      else
        page_content.downcase.include?(signal.downcase)
      end
    end
  end
end


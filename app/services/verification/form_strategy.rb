class Verification::FormStrategy < Verification::BaseStrategy
  def verify(current_url:, page_content:, recent_steps:)
    return fallback_to_ai(current_url: current_url, page_content: page_content, recent_steps: recent_steps) unless form_action?

    page_lower = page_content.downcase
    url_lower = current_url.downcase

    success_indicators = [
      "thank you",
      "success",
      "submitted",
      "confirmation",
      "received",
      "registered",
      "signed up",
      "logged in"
    ]

    has_success_message = success_indicators.any? { |indicator| page_lower.include?(indicator) }
    url_changed = recent_steps.any? { |s| s[:url_after] && s[:url_after] != s[:url_before] }

    if has_success_message && url_changed
      return { completed: true, reason: "Form submitted successfully with confirmation message", confidence: "high" }
    end

    if has_success_message
      return { completed: true, reason: "Found success/confirmation message after form submission", confidence: "high" }
    end

    if check_success_criteria(current_url, page_content, recent_steps) &&
       check_key_phrases(page_content) &&
       check_completion_signals(current_url, page_content, recent_steps)
      return { completed: true, reason: "Form success criteria met", confidence: "medium" }
    end

    fallback_to_ai(current_url: current_url, page_content: page_content, recent_steps: recent_steps)
  end

  private

  def form_action?
    @task_context.context_type == "form" ||
      @task_context.action_type == "fill_form" ||
      @task_context.goal.downcase.match?(/(submit|fill|form|sign up|register|login)/)
  end

  def fallback_to_ai(current_url:, page_content:, recent_steps:)
    begin
      ai_strategy = Verification::AIStrategy.new(@task_context)
      ai_strategy.verify(
        current_url: current_url,
        page_content: page_content,
        recent_steps: recent_steps
      )
    rescue NameError => e
      if e.message.include?("AIStrategy")
        { completed: false, reason: "Verification system unavailable", confidence: "low" }
      else
        raise
      end
    rescue => e
      { completed: false, reason: "Form verification failed: #{e.message}", confidence: "low" }
    end
  end
end


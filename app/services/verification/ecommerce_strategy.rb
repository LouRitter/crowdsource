class Verification::EcommerceStrategy < Verification::BaseStrategy
  def verify(current_url:, page_content:, recent_steps:)
    return fallback_to_ai(current_url: current_url, page_content: page_content, recent_steps: recent_steps) unless ecommerce_action?

    page_lower = page_content.downcase
    url_lower = current_url.downcase

    success_indicators = [
      "added to your basket",
      "added to basket",
      "added to cart",
      "item added",
      "successfully added",
      "in your basket",
      "in your cart",
      "checkout",
      "order confirmation"
    ]

    has_success_message = success_indicators.any? { |indicator| page_lower.include?(indicator) }
    has_query_param = current_url.include?("?")
    target_entity = @task_context.goal_analysis["target_entity"] || ""

    if @task_context.action_type == "add_to_cart"
      if has_success_message && check_key_phrases(page_content)
        return { completed: true, reason: "Found success message indicating correct item added to cart", confidence: "high" }
      end

      if has_query_param && check_key_phrases(page_content)
        target_found = target_entity.empty? || page_content.downcase.include?(target_entity.downcase.split(":").first.strip)
        if target_found
          return { completed: true, reason: "Query parameter present and target entity '#{target_entity}' found on page", confidence: "high" }
        else
          return { completed: false, reason: "Item added to basket, but target '#{target_entity}' not found on current page - wrong item may have been added", confidence: "low" }
        end
      end

      if has_query_param
        return { completed: false, reason: "Item added to basket, but cannot verify correct item was added - target entity '#{target_entity}' not clearly visible", confidence: "low" }
      end
    end

    if check_success_criteria(current_url, page_content, recent_steps) &&
       check_key_phrases(page_content) &&
       check_completion_signals(current_url, page_content, recent_steps)
      return { completed: true, reason: "E-commerce success criteria met", confidence: "medium" }
    end

    fallback_to_ai(current_url: current_url, page_content: page_content, recent_steps: recent_steps)
  end

  private

  def ecommerce_action?
    @task_context.context_type == "e-commerce" ||
      @task_context.action_type == "add_to_cart" ||
      @task_context.goal.downcase.match?(/(add to|cart|basket|purchase|buy|checkout)/)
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
      { completed: false, reason: "E-commerce verification failed: #{e.message}", confidence: "low" }
    end
  end
end


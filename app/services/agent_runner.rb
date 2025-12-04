require "openai"
require "json"
require "uri"

class AgentRunner
  MAX_STEPS = 10

  def initialize(url:, goal:, persona_key: :average_joe)
    @url = url
    @goal = goal
    @persona = AgentPersona.new(persona_key)
    @browser_service = BrowserService.new
    @history = []
    @client = OpenAI::Client.new(access_token: ENV.fetch("OPENAI_API_KEY"))
    @element_map = {}
    @previous_url = nil
    @action_history = []
    @steps = []
    @final_status = nil
    
    @goal_analyzer = GoalAnalyzer.new(goal)
    @goal_analysis = @goal_analyzer.analyze
    verification_strategy = select_verification_strategy(@goal_analysis)
    @task_context = TaskContext.new(
      goal: goal,
      goal_analysis: @goal_analysis,
      verification_strategy: verification_strategy
    )
  end

  def run
    puts "🤖 Booting Agent: #{@persona.name} (Literacy: #{@persona.tech_literacy}/10)"
    @browser_service.visit(@url)
    @previous_url = @browser_service.current_url

    MAX_STEPS.times do |step|
      puts "\n--- STEP #{step + 1} ---"

      current_url = @browser_service.current_url
      browser_instance = @browser_service.instance_variable_get(:@browser)
      dom_elements = DomDistiller.distill(browser_instance)
      @element_map = parse_dom_elements(dom_elements)

      if detect_loop?
        puts "⚠️ Detected loop - same action repeated. Giving up."
        @final_status = { status: "failed", reason: "Detected loop - same action repeated" }
        break
      end

      action = ask_brain(dom_elements, current_url)
      step_result = execute_action(action)
      @steps << step_result

      completion_signals = detect_completion_signals(step_result, action)
      
      if step_result[:needs_verification] || (completion_signals[:potential_completion] && @task_context.action_type == "add_to_cart")
        puts "🔍 Verifying correct item was added..."
        browser_instance = @browser_service.instance_variable_get(:@browser)
        page_content = browser_instance.evaluate("document.body.innerText")
        
        recent_steps_for_verification = @steps.last(5).map do |step|
          {
            thought: step[:thought],
            tool: step[:tool],
            url_before: step[:url_before],
            url_after: step[:url_after],
            feedback: step[:feedback]&.join("; ") || ""
          }
        end
        
        verification_result = @task_context.verification_strategy.verify(
          current_url: current_url,
          page_content: page_content,
          recent_steps: recent_steps_for_verification
        )
        
        if verification_result[:completed]
          puts "🎉 Task verified as completed: #{verification_result[:reason]}"
          @final_status = { status: "success", reason: verification_result[:reason] }
          break
        else
          puts "❌ Verification failed: #{verification_result[:reason]}"
          ux_feedback = generate_ux_feedback(verification_result, current_url, page_content)
          @final_status = { 
            status: "failed", 
            reason: verification_result[:reason],
            ux_feedback: ux_feedback
          }
          puts "💡 UX Feedback: #{ux_feedback}" if ux_feedback
          break
        end
      elsif completion_signals[:strong_signal]
        puts "🎉 Task completed (unverified): #{completion_signals[:reason]}"
        @final_status = { status: "success", reason: completion_signals[:reason] || "Task completed based on completion signals" }
        break
      elsif completion_signals[:potential_completion] || action["tool"] == "finish"
        browser_instance = @browser_service.instance_variable_get(:@browser)
        page_content = browser_instance.evaluate("document.body.innerText")
        
        recent_steps_for_verification = @steps.last(5).map do |step|
          {
            thought: step[:thought],
            tool: step[:tool],
            url_before: step[:url_before],
            url_after: step[:url_after],
            feedback: step[:feedback]&.join("; ") || ""
          }
        end
        
        verification_result = @task_context.verification_strategy.verify(
          current_url: current_url,
          page_content: page_content,
          recent_steps: recent_steps_for_verification
        )
        
        if verification_result[:completed]
          puts "🎉 Task verified as completed: #{verification_result[:reason]}"
          @final_status = { status: "success", reason: verification_result[:reason] }
          break
        else
          puts "⚠️ Verification unclear (#{verification_result[:reason]}), continuing..."
        end
      end

      break if action["tool"] == "give_up"

      sleep(1.5)
      new_url = @browser_service.current_url
      if new_url != current_url
        @previous_url = current_url
        puts "📍 URL changed: #{current_url} → #{new_url}"
      end
    end

    @final_status ||= { status: "incomplete", reason: "Reached max steps" }
    build_results
  ensure
    @browser_service.quit
  end

  private

  def parse_dom_elements(dom_elements)
    map = {}
    dom_elements.each do |element_string|
      parts = element_string.split(" | ")
      next if parts.empty?

      element_id = parts[0]
      tag = parts[1] if parts.length > 1
      original_selector = parts[2] if parts.length > 2
      text_part = parts.find { |p| p.start_with?('"') && p.end_with?('"') }
      href_part = parts.find { |p| p.start_with?("href=") && !p.start_with?("hrefAbsolute=") }
      href_absolute_part = parts.find { |p| p.start_with?("hrefAbsolute=") }

      selector = original_selector

      if href_part && tag == "a"
        href = href_part.gsub(/^href="/, "").gsub(/"$/, "")
        if href
          selectors_to_try = ["a[href=\"#{href}\"]"]
          
          if href_absolute_part
            href_absolute = href_absolute_part.gsub(/^hrefAbsolute="/, "").gsub(/"$/, "")
            selectors_to_try << "a[href=\"#{href_absolute}\"]"
          end
          
          begin
            uri = URI.parse(href)
            if uri.absolute?
              selectors_to_try << "a[href=\"#{uri.path}#{uri.query ? "?#{uri.query}" : ""}\"]"
            else
              selectors_to_try << "a[href=\"/#{href}\"]" unless href.start_with?("/")
              selectors_to_try << "a[href=\"#{href}\"]"
            end
          rescue URI::InvalidURIError
            selectors_to_try << "a[href=\"#{href}\"]"
          end
          
          selectors_to_try << original_selector if original_selector && original_selector != "a"
          selectors_to_try = selectors_to_try.compact.uniq
          
          map[element_id] = {
            selectors: selectors_to_try,
            text: text_part&.gsub(/^"/, "")&.gsub(/"$/, ""),
            tag: tag
          }
        end
      end
      
      unless map[element_id]
        selectors = [original_selector].compact.reject { |s| s == "a" || s == tag }
        selectors = [original_selector] if selectors.empty? && original_selector
        map[element_id] = {
          selectors: selectors,
          text: text_part&.gsub(/^"/, "")&.gsub(/"$/, ""),
          tag: tag
        }
      end
    end
    map
  end


  def detect_loop?
    return false if @action_history.length < 4

    last_four = @action_history.last(4)
    last_four.all? { |action| action == last_four.first }
  end

  def ask_brain(dom_elements, current_url)
    action_schema = <<~SCHEMA
      {
        "thought": "string - your natural thinking process. Break it down: What do you see? What are you looking for? What element matches what you need?",
        "tool": "click | type | finish | give_up",
        "parameters": {
          "element_id": "string - the element ID from the DOM list (for click/type)",
          "text": "string - text to type (only for type action)",
          "reason": "string - explanation (for finish/give_up)"
        }
      }
    SCHEMA

    prompt = <<~USER
      CURRENT URL: #{current_url}
      GOAL: #{@goal}
      
      VISIBLE INTERACTIVE ELEMENTS (with their text labels):
      #{dom_elements.join("\n")}
      
      RECENT HISTORY:
      #{@history.last(3).join(" -> ")}
      
      THINK STEP-BY-STEP LIKE A REAL USER:
      1. What do you see on this page? Scan the visible elements above and describe what's there.
      2. What do you need to do next to get closer to your goal? 
      3. What are you looking for? Think about what UI elements would help you achieve the goal (e.g., navigation links, action buttons, form fields, search boxes)
      4. Which element from the list above matches what you're looking for? Look at the text labels (in quotes) to identify it.
      5. Take action on that element.
      
      IMPORTANT: 
      - Express your thought process naturally, like you're thinking out loud
      - After actions that could complete the goal, verify completion by checking:
        1. Did the URL change? (especially if it added query parameters or navigated to a confirmation page)
        2. Are you on the correct page/context for the goal?
        3. Do you see any success messages, confirmations, or indicators that the goal was achieved?
        4. If adding to basket, verify you added the CORRECT item - check that the item name/title matches what you're looking for
      - If something seems wrong or confusing, think about why and what could make the experience better
      - If the goal appears to be achieved AND you've verified it, respond with tool: "finish"
      - If #{@task_context.requires_detail_page? ? "the goal requires navigating to a detail page first, do that before taking the final action. " : ""}you've tried the same action multiple times without progress, respond with tool: "give_up"
      - Use the element_id from the DOM list above, not the selector directly
      
      Respond with JSON matching this schema:
      #{action_schema}
      
      What is your next move?
    USER

    response = @client.chat(
      parameters: {
        model: "gpt-4o",
        messages: [
          { role: "system", content: @persona.system_prompt },
          { role: "user", content: prompt }
        ],
        response_format: { type: "json_object" },
        temperature: 0.7
      }
    )

    JSON.parse(response.dig("choices", 0, "message", "content"))
  rescue JSON::ParserError => e
    puts "⚠️ Failed to parse OpenAI response: #{e.message}"
    { "tool" => "give_up", "parameters" => { "reason" => "Invalid response from AI" } }
  rescue => e
    if e.message.include?("429") || e.message.include?("rate limit")
      puts "⚠️ Rate limit hit, waiting 10 seconds before retry..."
      sleep(10)
      retry
    else
      raise
    end
  end

  def execute_action(action)
    thought = action["thought"] || "No thought provided"
    tool = action["tool"]
    params = action["parameters"] || {}
    feedback = []

    puts "🤔 Thought: #{thought}"
    puts "👉 Action: #{tool}"

    @history << thought
    @action_history << "#{tool}_#{params['element_id']}"
    @action_history = @action_history.last(5)

    step_result = {
      thought: thought,
      tool: tool,
      parameters: params,
      url_before: @browser_service.current_url,
      feedback: []
    }

    begin
      case tool
      when "click"
        element_id = params["element_id"]
        element_info = @element_map[element_id]
        raise "Element ID not found: #{element_id}" unless element_info

        if element_info.is_a?(Hash)
          selectors = element_info[:selectors] || []
          element_text = element_info[:text]
        else
          selectors = [element_info]
          element_text = nil
        end
        
        selectors = selectors.compact.reject { |s| s.to_s.strip.empty? }
        raise "No valid selectors found for element #{element_id}" if selectors.empty?
        
        selector_used = nil
        click_success = false
        previous_url = @browser_service.current_url

        selectors.each do |sel|
          sel_str = sel.to_s.strip
          next if sel_str.empty?
          next if sel_str == "a" && selectors.length > 1
          
          begin
            puts "🖱️ Trying selector: #{sel_str}"
            @browser_service.click_element(sel_str)
            selector_used = sel_str
            click_success = true
            break
          rescue => e
            puts "  ❌ Failed: #{e.message}"
            next
          end
        end

        unless click_success
          raise "Could not click element with any selector: #{selectors.map(&:to_s).join(', ')}"
        end

        sleep(0.5)
        new_url = @browser_service.current_url
        step_result[:url_after] = new_url
        step_result[:selector] = selector_used
        step_result[:element_text] = element_text

        if new_url == previous_url
          feedback_msg = "URL did not change after click - element may not be interactive"
          puts "⚠️ #{feedback_msg}"
          step_result[:feedback] << feedback_msg
        else
          base_url_before = previous_url.split("?").first
          base_url_after = new_url.split("?").first
          
          if base_url_before == base_url_after && new_url.include?("?")
            feedback_msg = "URL changed with query parameter - potential completion signal"
            puts "✅ #{feedback_msg}"
            step_result[:feedback] << feedback_msg
            step_result[:needs_verification] = true
          else
            feedback_msg = "Successfully navigated to new page"
            puts "📍 #{feedback_msg}"
            step_result[:feedback] << feedback_msg
          end
        end
      when "type"
        element_id = params["element_id"]
        text = params["text"]
        element_info = @element_map[element_id]
        raise "Element ID not found: #{element_id}" unless element_info
        raise "Text not provided" unless text

        if element_info.is_a?(Hash)
          selectors = element_info[:selectors] || []
        else
          selectors = [element_info]
        end
        
        selectors = selectors.compact.reject { |s| s.to_s.strip.empty? }
        raise "No valid selectors found for element #{element_id}" if selectors.empty?

        selector_used = nil
        type_success = false

        selectors.each do |sel|
          sel_str = sel.to_s.strip
          next if sel_str.empty?
          
          begin
            puts "⌨️ Trying selector: #{sel_str}"
            @browser_service.type_text(sel_str, text)
            selector_used = sel_str
            type_success = true
            break
          rescue => e
            puts "  ❌ Failed: #{e.message}"
            next
          end
        end

        unless type_success
          raise "Could not type into element with any selector: #{selectors.map(&:to_s).join(', ')}"
        end

        step_result[:selector] = selector_used
        step_result[:text_typed] = text
        step_result[:feedback] << "Text entered successfully"
      when "finish"
        reason = params["reason"] || "Goal achieved"
        puts "🎉 Goal Achieved: #{reason}"
        @final_status = { status: "success", reason: reason }
        step_result[:feedback] << reason
      when "give_up"
        reason = params["reason"] || "Unable to complete task"
        puts "❌ Failed: #{reason}"
        @final_status = { status: "failed", reason: reason }
        step_result[:feedback] << reason
      else
        feedback_msg = "Unknown action: #{tool}"
        puts "⚠️ #{feedback_msg}"
        step_result[:feedback] << feedback_msg
      end
    rescue => e
      error_msg = "Error executing action: #{e.message}"
      puts "⚠️ #{error_msg}"
      step_result[:feedback] << error_msg
      step_result[:error] = e.message
    end

    step_result
  end

  def select_verification_strategy(goal_analysis)
    context_type = goal_analysis["context_type"]
    action_type = goal_analysis["action_type"]

    temp_context = TaskContext.new(
      goal: @goal,
      goal_analysis: goal_analysis,
      verification_strategy: nil
    )

    case context_type
    when "e-commerce"
      Verification::EcommerceStrategy.new(temp_context)
    when "form"
      Verification::FormStrategy.new(temp_context)
    else
      Verification::AIStrategy.new(temp_context)
    end
  rescue => e
    puts "⚠️ Strategy selection failed: #{e.message}, using AI strategy"
    temp_context = TaskContext.new(
      goal: @goal,
      goal_analysis: goal_analysis,
      verification_strategy: nil
    )
    Verification::AIStrategy.new(temp_context)
  end

  def detect_completion_signals(step_result, action)
    signals = @task_context.completion_signals
    url_changed = step_result[:url_after] && step_result[:url_after] != step_result[:url_before]
    
    potential_completion = false
    strong_signal = false
    reason = nil

    if action["tool"] == "finish"
      potential_completion = true
      strong_signal = true
      reason = "Agent marked task as finished"
    elsif url_changed
      previous_url = step_result[:url_before]
      new_url = step_result[:url_after]
      
      signals.each do |signal|
        case signal.downcase
        when /query param/, /query parameter/
          if new_url.include?("?") && previous_url.split("?").first == new_url.split("?").first
            potential_completion = true
            strong_signal = true
            reason = "URL changed with query parameter"
            break
          end
        when /url change/
          potential_completion = true
          reason = "URL changed significantly"
          break
        end
      end
      
      if @task_context.action_type == "add_to_cart" && new_url.include?("?")
        potential_completion = true
        strong_signal = false
        reason = "Add to cart action detected - verification needed to confirm correct item"
      end
    end

    { potential_completion: potential_completion, strong_signal: strong_signal, reason: reason }
  end

  def generate_ux_feedback(verification_result, current_url, page_content)
    return nil unless @task_context.action_type == "add_to_cart"
    
    target_entity = @task_context.goal_analysis["target_entity"] || ""
    on_detail_page = current_url.match?(/\/[^\/]+\.html$/) && !current_url.match?(/page-\d+\.html/)
    
    suggestions = []
    
    if on_detail_page
      suggestions << "Consider adding an 'Add to basket' button directly on the product detail page for the product being viewed, rather than only showing 'Add to basket' buttons for related products."
    else
      suggestions << "The 'Add to basket' button on listing pages makes it easy to accidentally add the wrong item. Consider adding an 'Add to basket' button on individual product detail pages to reduce errors."
    end
    
    if target_entity && !page_content.downcase.include?(target_entity.downcase.split(":").first.strip)
      suggestions << "When adding items to basket, ensure the correct product name is clearly visible and matches what the user intended to add."
    end
    
    suggestions.join(" ")
  end

  def build_results
    {
      persona: {
        name: @persona.name,
        key: @persona.instance_variable_get(:@key),
        tech_literacy: @persona.tech_literacy,
        patience_level: @persona.patience_level
      },
      goal: @goal,
      url: @url,
      final_status: @final_status,
      steps: @steps,
      total_steps: @steps.length,
      thought_history: @history
    }
  end
end
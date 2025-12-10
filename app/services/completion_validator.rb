require "openai"

class CompletionValidator
  include CompletionStatuses

  def initialize(goal:, current_url:, page_content:, recent_steps: [], strictness: 5, screenshot_base64: nil, goal_analysis: nil)
    @goal = goal
    @current_url = current_url
    @page_content = page_content
    @recent_steps = recent_steps
    @strictness = strictness
    @screenshot_base64 = screenshot_base64
    @goal_analysis = goal_analysis
    @client = OpenAIClient.client
  end

  def validate
    system_prompt = <<~PROMPT
      You are a skeptical validator with visual analysis capabilities. Your job is to verify if a goal has been UNEQUIVOCALLY completed based on:
      1. DOM content and text
      2. URL changes
      3. Recent actions taken
      4. SCREENSHOT VISUAL ANALYSIS (when provided) - This is CRITICAL for visual goals like dark mode, theme changes, UI toggles, etc.
      
      You must be evidence-based but practical:
      - If the screenshot/evidence clearly shows the goal is complete, return status: "#{CompletionStatuses::COMPLETED}"
      - If there are strong signals (URL changes, visual state matches goal, button clicks) but no explicit confirmation message, return status: "#{CompletionStatuses::LIKELY_COMPLETED}"
      - If there's insufficient evidence or the goal clearly isn't met, return status: "#{CompletionStatuses::INCOMPLETE}"
      - For visual goals (dark mode, theme, toggle, switch): The screenshot is the PRIMARY source of truth
      - Do not make unfounded assumptions
      
      Strictness level: #{@strictness}/10
      - Higher strictness = require more explicit proof for "#{CompletionStatuses::COMPLETED}", but still accept "#{CompletionStatuses::LIKELY_COMPLETED}" for strong signals
      - Lower strictness = more lenient about what counts as "#{CompletionStatuses::COMPLETED}"
      
      IMPORTANT: When a screenshot is provided, analyze it carefully. For visual goals like "switch to dark mode", 
      the screenshot showing a dark background with light text IS sufficient evidence of completion, even if 
      the DOM or URL hasn't changed significantly.
    PROMPT

    recent_actions = @recent_steps.map do |step|
      "- #{step[:tool]}: #{step[:thought]} (#{step[:url_before]} → #{step[:url_after]})"
    end.join("\n")

    # Extract key information from recent steps
    url_changes = @recent_steps.select { |s| s[:url_after] && s[:url_after] != s[:url_before] }
    form_submissions = @recent_steps.select { |s| s[:tool] == "type" && s[:url_after] != s[:url_before] }
    button_clicks = @recent_steps.select { |s| s[:tool] == "click" }
    
    user_prompt = <<~PROMPT
      ORIGINAL GOAL: #{@goal}
      
      CURRENT URL: #{@current_url}
      
      RECENT ACTIONS TAKEN:
      #{recent_actions}
      
      KEY SIGNALS:
      - URL changes: #{url_changes.length}
      - Form submissions: #{form_submissions.length}
      - Button clicks: #{button_clicks.length}
      
      PAGE CONTENT (text only):
      #{@page_content[0..2000]}
      
      #{@screenshot_base64 ? "SCREENSHOT ANALYSIS REQUIRED: A screenshot of the current page is provided for visual verification. 
      
      CRITICAL: You MUST analyze the screenshot carefully to determine if the goal has been achieved.
      
      ANALYZE THE SCREENSHOT FOR:
      1. Does the screenshot show that the goal '#{@goal}' has been completed?
      2. For navigation goals (e.g., 'find X page', 'go to Y', 'navigate to Z'): 
         - Are you ACTUALLY ON the target page? (Check URL and page content)
         - Or are you just seeing a LINK to the target page? (This is NOT completion)
         - The screenshot should show you're viewing the target page content, not a listing/index page with links
      3. For interaction goals (e.g., 'click X', 'fill form'): Does the screenshot show the action was successful?
      4. For visual goals (e.g., 'dark mode', 'theme'): Does the screenshot show the desired visual state?
      5. For text-based goals: Does the screenshot show the target text or content visible on the page?
      
      NAVIGATION GOAL VERIFICATION:
      - If the goal is to 'find' or 'go to' a specific page, verify you're ON that page, not just that a link exists
      - Look at the URL in the context - does it match the target page?
      - Look at the page content - is this the actual target page or just a page that links to it?
      - If you see 'Advanced Topics' as a link on a listing page, that's NOT completion - you need to be ON the Advanced Topics page itself
      
      The screenshot is the PRIMARY source of truth. Compare what you see in the screenshot to what the goal requires.
      If the screenshot clearly shows the goal is achieved, return 'completed' or 'likely_completed' even if other signals are weak.
      
      Be specific about what you see in the screenshot that indicates completion or lack thereof." : ""}
      
      #{@goal_analysis && @goal_analysis["requires_navigation"] ? "
      NAVIGATION GOAL DETECTED: This goal requires navigating to a specific page.
      - Target page indicators: #{@goal_analysis["target_page_indicators"]&.join(", ") || "Not specified"}
      - Current URL: #{@current_url}
      - You must verify the user is ON the target page, not just that a link to it exists
      - Check if the URL matches target page patterns
      - Check if page content indicates you're viewing the target page itself
      " : ""}
      
      QUESTION: Based on the ORIGINAL GOAL "#{@goal}" and ALL the evidence above (DOM, content, URL, AND screenshot if provided), 
      has the goal been unequivocally completed?
      
      Consider these completion indicators:
      1. URL changes to a success/confirmation page
      2. Page content contains success messages ("added", "success", "thank you", "completed")
      3. For "add to cart/basket" goals: URL query parameters changed OR cart icon updated
      4. For "login" goals: URL changed to dashboard/home OR page shows user info
      5. For "search" goals: Results page loaded OR search results visible
      6. For "submit form" goals: Confirmation message OR redirect to success page
      7. For "dark mode" or "theme" goals: Visual appearance of the page matches the requested theme (dark background, light text, etc.)
      8. For "toggle" or "switch" goals: Visual state matches the requested state (button toggled, switch flipped, etc.)
      9. For any visual/UI change goal: The screenshot shows the desired visual state
      
      CRITICAL FOR NAVIGATION GOALS:
      - Goals like "find X page", "go to X", "navigate to X", "open X page" require actually BEING ON that page
      - Seeing a LINK to the target page is NOT completion - you must be ON the target page
      - The URL should match or be on the target page (e.g., if goal is "find advanced topics page", URL should be something like /advanced-topics or the page content should clearly indicate you're ON that page)
      - The page content/screenshot should show you're viewing the target page, not just a link to it
      - If the screenshot shows a link to the target but you're still on a different page (like a listing/index page), the goal is NOT complete
      - Only mark navigation goals as complete if you can verify the user is actually ON the target page, not just that a link exists
      
      #{@screenshot_base64 ? "VISUAL ANALYSIS: Analyze the screenshot carefully. Look for visual indicators that the goal has been achieved. The screenshot is the PRIMARY source of truth for visual completion. If the screenshot shows the goal is achieved, return '#{CompletionStatuses::COMPLETED}' even if other signals are weak.
      - For dark mode: Check if the page has a dark background and light text
      - For theme changes: Verify the color scheme matches the requested theme
      - For UI toggles: Check if buttons/switches appear in the correct state
      - For form submissions: Look for success messages, confirmation dialogs, or page changes
      - For any visual goal: Compare the screenshot to what the goal describes
      
      The screenshot is the PRIMARY source of truth for visual completion. If the screenshot shows the goal is achieved, return 'completed' even if other signals are weak." : ""}
      
      Respond with JSON in this format:
      {
        "status": "#{CompletionStatuses::COMPLETED}" | "#{CompletionStatuses::LIKELY_COMPLETED}" | "#{CompletionStatuses::INCOMPLETE}",
        "confidence": 0-100,
        "reason": "Brief explanation of why you believe it is or isn't complete",
        "evidence": "What evidence supports this conclusion",
        "missing_evidence": "What specific evidence is missing (only if status is #{CompletionStatuses::INCOMPLETE} or #{CompletionStatuses::LIKELY_COMPLETED})"
      }
      
      IMPORTANT GUIDELINES:
      - "#{CompletionStatuses::COMPLETED}": Clear, explicit confirmation (success message, confirmation page, OR visual state matches goal)
      - "#{CompletionStatuses::LIKELY_COMPLETED}": Strong signals (URL change + relevant content, OR visual state strongly suggests completion) but no explicit confirmation
      - "#{CompletionStatuses::INCOMPLETE}": Insufficient evidence or goal clearly not met
      - For e-commerce "add to basket/cart": URL query parameter change OR cart-related content is a STRONG signal
      - For visual goals (dark mode, theme, toggle): If the screenshot shows the desired visual state, return "#{CompletionStatuses::COMPLETED}" or "#{CompletionStatuses::LIKELY_COMPLETED}"
      - Be practical: If the user clicked "Add to cart" and URL changed, it's likely completed unless you see error messages
      - For visual goals: The screenshot is the PRIMARY source of truth. If it shows the goal is achieved, return "#{CompletionStatuses::COMPLETED}" even if DOM/URL haven't changed
      
      CRITICAL FOR NAVIGATION GOALS:
      - Goals containing "find X page", "go to X", "navigate to X", "open X page" require being ON that page
      - If you see a link to the target page but you're still on a listing/index page, return "#{CompletionStatuses::INCOMPLETE}"
      - The URL should indicate you're on the target page (e.g., /advanced-topics, not /pages/)
      - The page content should be the target page content, not a list of links
      - Only return "completed" if you can verify the user is actually viewing the target page
      
      CRITICAL FOR VISUAL GOALS:
      - If the goal is "switch to dark mode" and the screenshot shows a dark background with light text, return "#{CompletionStatuses::COMPLETED}"
      - If the goal is "toggle X" and the screenshot shows X in the toggled state, return "#{CompletionStatuses::COMPLETED}"
      - Do NOT require additional confirmation if the visual state clearly matches the goal
    PROMPT

    messages = [
      { role: "system", content: system_prompt },
      { role: "user", content: user_prompt }
    ]
    
    # Add screenshot if available for visual verification
    if @screenshot_base64
      messages << {
        role: "user",
        content: [
          {
            type: "image_url",
            image_url: {
              url: "data:image/png;base64,#{@screenshot_base64}"
            }
          }
        ]
      }
    end
    
    response = @client.chat(
      parameters: {
        model: "gpt-4o",
        messages: messages,
        response_format: { type: "json_object" },
        temperature: 0
      }
    )

    result = JSON.parse(response.dig("choices", 0, "message", "content"))
    
    status = result["status"] || CompletionStatuses::INCOMPLETE
    
    {
      status: status,
      completed: CompletionStatuses.completed?(status),
      confidence: result["confidence"],
      reason: result["reason"],
      evidence: result["evidence"],
      missing_evidence: result["missing_evidence"]
    }
  rescue JSON::ParserError => e
    {
      status: CompletionStatuses::INCOMPLETE,
      completed: false,
      confidence: 0,
      reason: "Failed to parse validation response",
      evidence: nil,
      missing_evidence: "Validator error: #{e.message}"
    }
  rescue => e
    {
      status: CompletionStatuses::INCOMPLETE,
      completed: false,
      confidence: 0,
      reason: "Validation error occurred",
      evidence: nil,
      missing_evidence: "Error: #{e.message}"
    }
  end
end


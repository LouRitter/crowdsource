require "openai"
require "json"

class GoalAnalyzer
  def initialize(goal)
    @goal = goal
    @client = OpenAIClient.client
    @analysis = nil
  end

  def analyze
    return @analysis if @analysis

    schema = {
      "action_type" => "string - primary action: add_to_cart, search, navigate, fill_form, extract_data, etc.",
      "target_entity" => "string - what the user is looking for or interacting with",
      "success_criteria" => "array of strings - what indicates task completion",
      "context_type" => "string - domain context: e-commerce, documentation, form, navigation, search, etc.",
      "key_phrases" => "array of strings - important phrases from goal",
      "requires_detail_page" => "boolean - whether task requires navigating to a detail page first",
      "completion_signals" => "array of strings - what to look for to detect completion",
      "domain_knowledge" => "string - brief domain context that would help understand this task (e.g., 'JavaScript is a programming language, Array.map is a method')",
      "likely_element_patterns" => "array of strings - what kinds of UI elements would likely help (e.g., 'search input', 'navigation menus', 'dropdown filters')",
      "navigation_strategy" => "string - recommended approach: 'use_search', 'browse_hierarchy', 'use_filters', 'direct_action', etc.",
      "key_terms_to_match" => "array of strings - specific terms that should appear in element text/labels when on the right path",
      "requires_navigation" => "boolean - true if goal requires navigating to a specific page (e.g., 'find X page', 'go to Y')",
      "target_page_indicators" => "array of strings - what indicates you're ON the target page (URL patterns, page titles, content that appears only on target page)"
    }

    prompt = <<~PROMPT
      Analyze this user goal and extract structured information to help an AI agent understand the task context:

      GOAL: #{@goal}

      Provide:
      1. Primary action type (what the user wants to do)
      2. Target entity (what they're interacting with)
      3. Success criteria (how to know it's done) - For navigation goals, specify that the user must be ON the target page, not just see a link to it
      4. Context type (domain/website type)
      5. Key phrases that should appear when task is complete
      6. Whether a detail page is needed before action
      7. What signals indicate completion - For navigation goals, include URL matching the target page and page content indicating you're ON that page
      8. **Domain knowledge** - Brief context about the domain/topic that would help understand what the user is looking for (e.g., if they're looking for "Array.map", explain what that is)
      9. **Likely element patterns** - What kinds of UI elements would typically help achieve this goal
      10. **Navigation strategy** - Best approach to find what they need
      11. **Key terms to match** - Specific words/phrases that should appear in element text when on the right path
      12. **Requires_navigation** - Boolean: Does this goal require actually navigating to a specific page? (true for "find X page", "go to Y", "navigate to Z")
      13. **Target_page_indicators** - Array of strings: What indicates you're ON the target page (URL patterns, page titles, content markers)

      Respond with JSON matching this schema:
      #{JSON.pretty_generate(schema)}
    PROMPT

    response = @client.chat(
      parameters: {
        model: "gpt-4o",
        messages: [
          { role: "system", content: "You are a goal analysis agent. Extract structured intent from natural language goals." },
          { role: "user", content: prompt }
        ],
        response_format: { type: "json_object" },
        temperature: 0.3
      }
    )

    @analysis = JSON.parse(response.dig("choices", 0, "message", "content"))
  rescue => e
    puts "⚠️ Goal analysis failed: #{e.message}, using fallback"
    @analysis = fallback_analysis
  end

  def action_type
    analyze["action_type"]
  end

  def target_entity
    analyze["target_entity"]
  end

  def success_criteria
    analyze["success_criteria"] || []
  end

  def context_type
    analyze["context_type"] || "general"
  end

  def key_phrases
    analyze["key_phrases"] || []
  end

  def requires_detail_page?
    analyze["requires_detail_page"] == true
  end

  def completion_signals
    analyze["completion_signals"] || []
  end

  def domain_knowledge
    analyze["domain_knowledge"] || ""
  end

  def likely_element_patterns
    analyze["likely_element_patterns"] || []
  end

  def navigation_strategy
    analyze["navigation_strategy"] || "explore"
  end

  def key_terms_to_match
    analyze["key_terms_to_match"] || []
  end

  def requires_navigation?
    analyze["requires_navigation"] == true
  end

  def target_page_indicators
    analyze["target_page_indicators"] || []
  end

  def suggest_next_action(current_url:, page_content:, recent_steps: [], visible_elements: [], screenshot_base64: nil)
    return nil unless @analysis

    recent_actions_summary = recent_steps.last(5).map do |step|
      "- #{step[:tool] || step['tool']}: #{step[:thought] || step['thought']} (#{step[:url_before] || step['url_before']} → #{step[:url_after] || step['url_after']})"
    end.join("\n")

    visible_elements_summary = visible_elements.first(20).join("\n")

    prompt = <<~PROMPT
      ORIGINAL GOAL: #{@goal}
      
      CURRENT STATE:
      - URL: #{current_url}
      - Page Content (first 1000 chars): #{page_content[0..1000]}
      - Visible Elements (first 20): #{visible_elements_summary}
      
      RECENT ACTIONS TAKEN:
      #{recent_actions_summary || "No actions taken yet"}
      
      GOAL ANALYSIS:
      - Action Type: #{@analysis['action_type']}
      - Target Entity: #{@analysis['target_entity']}
      - Success Criteria: #{@analysis['success_criteria']&.join(', ')}
      - Navigation Strategy: #{@analysis['navigation_strategy']}
      - Key Terms to Match: #{@analysis['key_terms_to_match']&.join(', ')}
      - Likely Element Patterns: #{@analysis['likely_element_patterns']&.join(', ')}
      
      #{screenshot_base64 ? "SCREENSHOT: A screenshot of the current page is provided for context." : ""}
      
      Based on the ORIGINAL GOAL and the CURRENT PROGRESS, suggest the NEXT ACTION the agent should take.
      
      Consider:
      1. What has been accomplished so far?
      2. What still needs to be done to achieve the goal?
      3. What is the best next step given the current page state?
      4. Are there any visible elements that match the goal requirements?
      5. Should the agent navigate, interact, search, or wait?
      
      Respond with JSON in this format:
      {
        "suggested_action": "string - specific action to take (e.g., 'click the search button', 'type in the search field', 'navigate to X page', 'click on Y element')",
        "action_type": "string - type of action: 'click', 'type', 'navigate', 'wait', 'search', etc.",
        "target_element": "string - what element to interact with (if applicable)",
        "reasoning": "string - why this action is suggested",
        "progress_assessment": "string - what has been accomplished and what remains",
        "confidence": "number 0-100 - confidence in this suggestion",
        "alternative_actions": "array of strings - other viable options if this doesn't work"
      }
    PROMPT

    messages = [
      { role: "system", content: "You are a strategic goal analyzer. Based on the original goal and current progress, suggest the best next action to move closer to completion." },
      { role: "user", content: prompt }
    ]

    if screenshot_base64
      messages << {
        role: "user",
        content: [
          {
            type: "image_url",
            image_url: {
              url: "data:image/png;base64,#{screenshot_base64}"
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
        temperature: 0.3
      }
    )

    JSON.parse(response.dig("choices", 0, "message", "content"))
  rescue => e
    puts "⚠️ Next action suggestion failed: #{e.message}"
    {
      "suggested_action" => "Continue exploring the page",
      "action_type" => "explore",
      "target_element" => nil,
      "reasoning" => "Unable to generate suggestion",
      "progress_assessment" => "Analysis unavailable",
      "confidence" => 0,
      "alternative_actions" => []
    }
  end

  def break_down_goal
    return @goal_breakdown if @goal_breakdown

    analysis = analyze

    schema = {
      "major_goals" => "array of objects, each with: id (number), description (string), minor_goals (array of objects with: id (number), description (string), depends_on (array of minor goal ids, optional))",
      "estimated_complexity" => "string - overall complexity: 'simple', 'moderate', 'complex'"
    }

    prompt = <<~PROMPT
      Break down this user goal into a hierarchical structure of major and minor goals:

      ORIGINAL GOAL: #{@goal}
      
      GOAL ANALYSIS:
      - Action Type: #{analysis['action_type']}
      - Target Entity: #{analysis['target_entity']}
      - Context Type: #{analysis['context_type']}
      - Navigation Strategy: #{analysis['navigation_strategy']}
      - Requires Detail Page: #{analysis['requires_detail_page']}
      
      CRITICAL CONSTRAINT: The agent has a MAXIMUM of 10 steps to complete the entire goal. 
      You MUST create a breakdown with MAXIMUM 5 MINOR GOALS TOTAL.
      
      Create a breakdown where:
      1. **Major Goals** are high-level milestones (e.g., "Fill out the form", "Submit the form", "Navigate to target page")
      2. **Minor Goals** are USER-LEVEL ACTIONS, not technical micro-steps
      
      MINOR GOAL REQUIREMENTS (MAX 5 TOTAL):
      - Each minor goal must be a meaningful user action that a real person would recognize
      - DO NOT create separate goals for: "detect form", "focus field", "verify element exists", "click field", "type in field 1", "type in field 2"
      - DO create consolidated goals like: "Fill out all form fields", "Submit or reset the form", "Navigate to target page"
      - For form tasks: ONE goal "Fill out all form fields" (not separate goals for each field)
      - For navigation: ONE goal "Navigate to target page" (not "Find link", "Click link", "Verify" as separate goals)
      - Each minor goal should represent significant progress toward completion
      - Focus on what a USER would do, not what the AGENT needs to do technically
      
      EXAMPLES:
      ✅ GOOD: "Fill out all form fields with test data"
      ✅ GOOD: "Submit or reset the form"  
      ✅ GOOD: "Navigate to the target page"
      ❌ BAD: "Click on the first input field"
      ❌ BAD: "Type text into title field"
      ❌ BAD: "Detect form presence"
      ❌ BAD: "Focus on input element"
      
      IMPORTANT FOR NAVIGATION GOALS:
      - If the goal is to "find X page", "go to X", or "navigate to X", you MUST include a minor goal to "Click on the link to X page" or "Navigate to X page"
      - Simply finding a link to the target page is NOT enough - you must actually click it and navigate to that page
      - The final minor goal should be "Verify you are on the X page" or "Confirm navigation to X page"
      
      Each minor goal can optionally depend on other minor goals within the same major goal.
      Major goals should be ordered sequentially (you typically need to complete one before moving to the next).
      
      STRATEGY FOR 5 MINOR GOALS MAXIMUM:
      - For form filling: 1-2 major goals with 2-3 minor goals TOTAL (e.g., "Fill out form", "Submit/reset form")
      - For navigation: 1 major goal with 1-2 minor goals TOTAL (e.g., "Navigate to target page", "Verify on target page")
      - For complex tasks: 2 major goals with 2-3 minor goals TOTAL
      - Remember: The agent needs multiple steps per minor goal (to fill fields, navigate, etc.), so keep minor goals high-level
      
      Example structure for "fill out form and reset":
      {
        "major_goals": [
          {
            "id": 1,
            "description": "Fill out the form",
            "minor_goals": [
              { "id": 1, "description": "Fill out all form fields with test data", "depends_on": [] }
            ]
          },
          {
            "id": 2,
            "description": "Reset the form",
            "minor_goals": [
              { "id": 2, "description": "Click the reset button to clear the form", "depends_on": [1] }
            ]
          }
        ],
        "estimated_complexity": "simple"
      }
      
      Note: This example has only 2 minor goals total, allowing 8 steps for the agent to actually fill multiple fields and reset.
      
      Respond with JSON matching this schema:
      #{JSON.pretty_generate(schema)}
    PROMPT

    response = @client.chat(
      parameters: {
        model: "gpt-4o",
        messages: [
          { role: "system", content: "You are a goal decomposition agent. Break down complex goals into manageable major and minor sub-goals with clear dependencies." },
          { role: "user", content: prompt }
        ],
        response_format: { type: "json_object" },
        temperature: 0.3
      }
    )

    breakdown_data = JSON.parse(response.dig("choices", 0, "message", "content"))
    
    @goal_breakdown = normalize_breakdown(breakdown_data)
  rescue => e
    puts "⚠️ Goal breakdown failed: #{e.message}, using fallback"
    @goal_breakdown = fallback_breakdown
  end

  def to_h
    analyze
  end

  private

  def normalize_breakdown(data)
    major_goals = (data["major_goals"] || []).map.with_index(1) do |mg, idx|
      {
        id: idx,
        description: mg["description"] || mg[:description] || "Major goal #{idx}",
        status: :pending,
        minor_goals: (mg["minor_goals"] || mg[:minor_goals] || []).map.with_index(1) do |mig, mig_idx|
          minor_id = (idx - 1) * 100 + mig_idx
          {
            id: minor_id,
            description: mig["description"] || mig[:description] || "Minor goal #{mig_idx}",
            status: :pending,
            depends_on: mig["depends_on"] || mig[:depends_on] || []
          }
        end
      }
    end

    # Count total minor goals and warn if too many
    total_minor_goals = major_goals.sum { |mg| mg[:minor_goals].length }
    # CRITICAL: Enforce maximum of 5 minor goals total
    # This ensures the agent can complete tasks within 10 steps
    if total_minor_goals > 5
      puts "⚠️ Warning: Goal breakdown has #{total_minor_goals} minor goals, but maximum is 5. Consolidating..."
      # Try to consolidate by merging adjacent minor goals in the same major goal
      major_goals = consolidate_minor_goals(major_goals, max_total: 5)
      total_minor_goals = major_goals.sum { |mg| mg[:minor_goals].length }
      puts "   After consolidation: #{total_minor_goals} minor goals"
      
      # If still too many, force merge remaining goals
      if total_minor_goals > 5
        puts "⚠️ Still too many goals (#{total_minor_goals}), forcing aggressive consolidation..."
        major_goals = force_consolidate_to_max(major_goals, max_total: 5)
        total_minor_goals = major_goals.sum { |mg| mg[:minor_goals].length }
        puts "   After forced consolidation: #{total_minor_goals} minor goals"
      end
    end

    {
      major_goals: major_goals,
      current_major_goal_id: major_goals.any? ? major_goals.first[:id] : nil,
      current_minor_goal_id: major_goals.any? && major_goals.first[:minor_goals].any? ? major_goals.first[:minor_goals].first[:id] : nil,
      estimated_complexity: data["estimated_complexity"] || "moderate"
    }
  end

  def consolidate_minor_goals(major_goals, max_total: 5)
    consolidated = []
    current_minor_count = 0
    
    major_goals.each do |major_goal|
      if current_minor_count + major_goal[:minor_goals].length <= max_total
        consolidated << major_goal
        current_minor_count += major_goal[:minor_goals].length
      else
        # Need to consolidate this major goal's minor goals
        remaining_slots = max_total - current_minor_count
        if remaining_slots > 0
          # Take first N minor goals and merge the rest
          keep_minors = major_goal[:minor_goals].first(remaining_slots - 1)
          remaining_minors = major_goal[:minor_goals].drop(remaining_slots - 1)
          
          if remaining_minors.any?
            # Merge remaining into last kept goal
            last_kept = keep_minors.last
            if last_kept
              merged_desc = remaining_minors.map { |m| m[:description] }.join(" then ")
              last_kept[:description] = "#{last_kept[:description]} then #{merged_desc}"
            end
          end
          
          consolidated << {
            id: major_goal[:id],
            description: major_goal[:description],
            status: major_goal[:status],
            minor_goals: keep_minors
          }
          current_minor_count += keep_minors.length
        end
        break # Can't fit more
      end
    end
    
    consolidated
  end

  def fallback_breakdown
    {
      major_goals: [
        {
          id: 1,
          description: "Complete the goal: #{@goal}",
          status: :pending,
          minor_goals: [
            {
              id: 1,
              description: "Work towards: #{@goal}",
              status: :pending,
              depends_on: []
            }
          ]
        }
      ],
      current_major_goal_id: 1,
      current_minor_goal_id: 1,
      estimated_complexity: "moderate"
    }
  end

  def fallback_analysis
    {
      "action_type" => "general",
      "target_entity" => @goal,
      "success_criteria" => ["goal achieved"],
      "context_type" => "general",
      "key_phrases" => [],
      "requires_detail_page" => false,
      "completion_signals" => ["URL change", "page content change"],
      "domain_knowledge" => "",
      "likely_element_patterns" => ["navigation links", "buttons", "input fields"],
      "navigation_strategy" => "explore",
      "key_terms_to_match" => []
    }
  end
end


require "openai"
require "json"

class GoalAnalyzer
  def initialize(goal)
    @goal = goal
    @client = OpenAI::Client.new(access_token: ENV.fetch("OPENAI_API_KEY"))
    @analysis = nil
  end

  def analyze
    return @analysis if @analysis

    schema = {
      "action_type" => "string - primary action: add_to_cart, search, navigate, fill_form, extract_data, etc.",
      "target_entity" => "string - what the user is looking for or interacting with (e.g., 'book X', 'product', 'form field')",
      "success_criteria" => "array of strings - what indicates task completion (e.g., ['item in cart', 'form submitted', 'data extracted'])",
      "context_type" => "string - domain context: e-commerce, form, navigation, search, etc. or 'general'",
      "key_phrases" => "array of strings - important phrases from goal that should be verified",
      "requires_detail_page" => "boolean - whether task requires navigating to a detail/product page first",
      "completion_signals" => "array of strings - what to look for to detect completion (e.g., ['URL change with query param', 'success message', 'confirmation page'])"
    }

    prompt = <<~PROMPT
      Analyze this user goal and extract structured information:

      GOAL: #{@goal}

      Extract:
      1. Primary action type (what the user wants to do)
      2. Target entity (what they're interacting with)
      3. Success criteria (how to know it's done)
      4. Context type (domain/website type if identifiable)
      5. Key phrases that should appear when task is complete
      6. Whether a detail page is needed before action
      7. What signals indicate completion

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

  def to_h
    analyze
  end

  private

  def fallback_analysis
    {
      "action_type" => "general",
      "target_entity" => @goal,
      "success_criteria" => ["goal achieved"],
      "context_type" => "general",
      "key_phrases" => [],
      "requires_detail_page" => false,
      "completion_signals" => ["URL change", "page content change"]
    }
  end
end


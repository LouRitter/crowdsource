require "openai"
require "json"

class Verification::AIStrategy < Verification::BaseStrategy
  def initialize(task_context)
    super(task_context)
    @client = OpenAI::Client.new(access_token: ENV.fetch("OPENAI_API_KEY"))
  end

  def verify(current_url:, page_content:, recent_steps:)
    recent_actions = recent_steps.map do |step|
      {
        thought: step[:thought],
        action: step[:tool] || step[:action],
        url_before: step[:url_before],
        url_after: step[:url_after],
        feedback: step[:feedback] || ""
      }
    end

    prompt = <<~PROMPT
      Analyze if the user's goal has been completed.

      ORIGINAL GOAL: #{@goal}
      
      GOAL ANALYSIS:
      - Action Type: #{@goal_analysis["action_type"]}
      - Target Entity: #{@goal_analysis["target_entity"]}
      - Success Criteria: #{@goal_analysis["success_criteria"]&.join(", ")}
      - Context: #{@goal_analysis["context_type"]}
      - Key Phrases: #{@goal_analysis["key_phrases"]&.join(", ")}

      CURRENT STATE:
      - URL: #{current_url}
      - Page Content (first 500 chars): #{page_content[0..500]}

      RECENT ACTIONS:
      #{recent_actions.map.with_index { |a, i| "#{i + 1}. #{a[:thought]}\n   Action: #{a[:action]}\n   URL: #{a[:url_before]} → #{a[:url_after]}\n   Feedback: #{a[:feedback]}" }.join("\n\n")}

      Determine if the goal has been completed. Consider:
      1. Have all success criteria been met?
      2. Are key phrases present on the page?
      3. Do completion signals indicate success?
      4. Is the user on the correct page/context?

      Respond with JSON:
      {
        "completed": true/false,
        "reason": "brief explanation",
        "confidence": "high/medium/low"
      }
    PROMPT

    response = @client.chat(
      parameters: {
        model: "gpt-4o",
        messages: [
          { role: "system", content: "You are a task verification agent. Analyze if a user's goal has been completed based on the current state and recent actions. Be thorough but fair." },
          { role: "user", content: prompt }
        ],
        response_format: { type: "json_object" },
        temperature: 0.3
      }
    )

    result = JSON.parse(response.dig("choices", 0, "message", "content"))
    {
      completed: result["completed"] == true,
      reason: result["reason"] || "Analyzed by AI verification",
      confidence: result["confidence"] || "unknown"
    }
  rescue => e
    puts "⚠️ AI verification failed: #{e.message}"
    fallback_verification(current_url, page_content, recent_steps)
  end

  private

  def fallback_verification(current_url, page_content, recent_steps)
    if check_success_criteria(current_url, page_content, recent_steps) &&
       check_key_phrases(page_content) &&
       check_completion_signals(current_url, page_content, recent_steps)
      { completed: true, reason: "Fallback verification: criteria met", confidence: "medium" }
    else
      { completed: false, reason: "Fallback verification: criteria not met", confidence: "low" }
    end
  end
end


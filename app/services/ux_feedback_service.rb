require "openai"
require "erb"

class UxFeedbackService
  include CompletionStatuses
  include TestStatuses

  def initialize(audit:, goal:, steps:, final_status:, url:, persona:)
    @audit = audit
    @goal = goal
    @steps = steps
    @final_status = final_status
    @url = url
    @persona = persona
    @client = OpenAIClient.client
  end

  def generate_feedback
    puts "[UX Feedback Service] generate_feedback called"
    log("🎨 Starting UX feedback generation...", type: :info)
    puts "[UX Feedback Service] Logged start message"
    
    unless @audit
      error_msg = "No audit record provided"
      log("⚠️ #{error_msg}", type: :warning)
      puts "[UX Feedback Service] ERROR: #{error_msg}"
      return { "error" => error_msg, "generated_at" => Time.current.iso8601 }
    end

    puts "[UX Feedback Service] Audit found: ID=#{@audit.id}"
    log("📸 Capturing final screenshot...", type: :info)
    puts "[UX Feedback Service] Capturing screenshot..."
    final_screenshot = capture_final_screenshot
    puts "[UX Feedback Service] Screenshot captured: #{final_screenshot ? 'YES' : 'NO'}"
    
    log("📄 Capturing page content...", type: :info)
    puts "[UX Feedback Service] Capturing page content..."
    page_content = capture_page_content
    puts "[UX Feedback Service] Page content length: #{page_content.length} chars"

    system_prompt = build_system_prompt
    user_prompt_content = build_user_prompt(page_content, final_screenshot)

    messages = [
      { role: "system", content: system_prompt }
    ]

    if final_screenshot && final_screenshot.present?
      messages << {
        role: "user",
        content: [
          { type: "text", text: user_prompt_content },
          {
            type: "image_url",
            image_url: {
              url: "data:image/png;base64,#{final_screenshot}"
            }
          }
        ]
      }
    else
      messages << { role: "user", content: user_prompt_content }
    end

    log("🤖 Sending request to OpenAI GPT-4o for UX analysis...", type: :info)
    
    response = @client.chat(
      parameters: {
        model: "gpt-4o",
        messages: messages,
        temperature: 0.7,
        max_tokens: 2000
      }
    )

    feedback_text = response.dig("choices", 0, "message", "content")
    
    if feedback_text.nil? || feedback_text.empty?
      log("⚠️ OpenAI returned empty response", type: :warning)
      raise "OpenAI returned empty response"
    end
    
    log("✅ Received UX feedback from OpenAI (#{feedback_text.length} characters)", type: :info)
    parsed_feedback = parse_feedback(feedback_text)

    {
      "raw_feedback" => feedback_text,
      "summary" => parsed_feedback[:summary],
      "strengths" => parsed_feedback[:strengths],
      "issues" => parsed_feedback[:issues],
      "recommendations" => parsed_feedback[:recommendations],
      "ux_principles_referenced" => parsed_feedback[:principles_referenced],
      "generated_at" => Time.current.iso8601
    }
  rescue => e
    log("⚠️ Failed to generate UX feedback: #{e.message}", type: :warning)
    {
      "error" => e.message,
      "generated_at" => Time.current.iso8601
    }
  end

  private

  def build_system_prompt
    <<~PROMPT
      You are a Senior UX Designer with expertise in user experience design, usability principles, and design systems from leading technology companies.

      Your role is to analyze user testing sessions and provide actionable UX feedback and recommendations based on established UX principles and best practices.

      UX FRAMEWORKS TO REFERENCE:

      1. **Nielsen's 10 Usability Heuristics:**
         - Visibility of system status
         - Match between system and real world
         - User control and freedom
         - Consistency and standards
         - Error prevention
         - Recognition rather than recall
         - Flexibility and efficiency of use
         - Aesthetic and minimalist design
         - Help users recognize, diagnose, and recover from errors
         - Help and documentation

      2. **Google Material Design Principles:**
         - Material is the metaphor
         - Bold, graphic, intentional
         - Motion provides meaning
         - Clear hierarchy and affordances
         - Consistent interaction patterns
         - Accessible design (WCAG compliance)

      3. **Apple Human Interface Guidelines:**
         - Clarity: Clear, legible text; meaningful icons; appropriate spacing
         - Deference: UI helps users understand content without competing with it
         - Depth: Visual layers and realistic motion communicate hierarchy
         - Consistency: Familiar standards and paradigms
         - Feedback: Acknowledge actions and show results

      4. **Microsoft Fluent Design System:**
         - Light (illumination)
         - Depth (layering)
         - Motion (animation)
         - Material (physical properties)
         - Scale (responsive design)

      5. **Don Norman's Design Principles:**
         - Discoverability: Can users find features?
         - Feedback: Clear response to actions
         - Conceptual model: Mental model matches interface
         - Affordances: Perceived and actual properties
         - Signifiers: Signals about affordances
         - Mapping: Relationship between controls and effects
         - Constraints: Limitations that guide users

      6. **Jakob's Law:**
         - Users spend most of their time on other sites
         - They prefer your site to work the same way as all the other sites they already know

      7. **Fitts's Law:**
         - Time to acquire a target is a function of distance and size
         - Larger and closer targets are easier to click

      8. **Accessibility Standards (WCAG 2.1):**
         - Perceivable: Information must be presentable in ways users can perceive
         - Operable: Interface components must be operable
         - Understandable: Information and UI operation must be understandable
         - Robust: Content must be robust enough for assistive technologies

      ANALYSIS FRAMEWORK:

      For each test session, analyze:
      1. **Task Success**: Was the user able to complete the goal? If not, what barriers existed?
      2. **Efficiency**: How many steps were required? Could it be simplified?
      3. **Error Prevention**: Were there confusing elements that led to mistakes?
      4. **Visual Hierarchy**: Is information architecture clear?
      5. **Navigation Patterns**: Is navigation intuitive and consistent?
      6. **Feedback Mechanisms**: Does the system provide clear feedback?
      7. **Affordances**: Are interactive elements clearly identifiable?
      8. **Accessibility**: Are there barriers for users with different abilities?

      OUTPUT FORMAT:

      Provide feedback in the following structure:

      SUMMARY: [2-3 sentence overview of the UX experience]

      STRENGTHS:
      - [Positive UX aspects observed]
      - [What worked well]

      ISSUES:
      - [Specific UX problems identified]
      - [Barriers to task completion]
      - [Confusing or problematic elements]

      RECOMMENDATIONS:
      - [Actionable improvement suggestions with principle references]
      - [Specific changes that align with established UX best practices]
      - [Priority level: High/Medium/Low for each recommendation]

      PRINCIPLES_REFERENCED:
      - [List of specific UX principles/theories referenced (e.g., "Nielsen's Heuristic #1: Visibility of System Status")]

      Be specific, actionable, and reference which UX principles support your recommendations. Focus on improvements related to the tested functionality.
    PROMPT
  end

  def build_user_prompt(page_content, screenshot_base64)
    test_status = CompletionStatuses.completed?(@final_status[:status]) ? TestStatuses::PASSED : TestStatuses::FAILED
    
    steps_summary = @steps.map.with_index do |step, idx|
      "Step #{idx + 1}: #{step[:thought]} | Tool: #{step[:tool]} | URL: #{step[:url_after] || step[:url_before]}"
    end.join("\n")

    prompt = <<~PROMPT
      USER TEST SESSION ANALYSIS REQUEST

      TEST DETAILS:
      - Goal: #{@goal}
      - Status: #{test_status}
      - Reason: #{@final_status[:reason] || "N/A"}
      - User Persona: #{@persona.name} (Tech Literacy: #{@persona.tech_literacy}/10, Patience: #{@persona.patience_level}/10)
      - Total Steps: #{@steps.length}
      - Final URL: #{@url}

      TEST STEPS:
      #{steps_summary}

      #{test_status == TestStatuses::FAILED ? "
      FAILURE ANALYSIS:
      The user was unable to complete the goal. Analyze:
      - What specific UX barriers prevented task completion?
      - Where did the user get stuck or confused?
      - What design elements were unclear or misleading?
      - How could the interface be improved to prevent this failure?
      " : "
      SUCCESS ANALYSIS:
      The user completed the goal. Analyze:
      - Was the journey efficient or could it be streamlined?
      - Were there any confusing moments even though they succeeded?
      - What UX patterns helped them succeed?
      - How could the experience be improved further?
      "}

      PAGE CONTENT (Final State):
      #{page_content[0..3000]}

      #{screenshot_base64 ? "SCREENSHOT: A screenshot of the final page state is provided for visual analysis. Analyze the visual design, layout, hierarchy, and affordances." : ""}

      Based on the test session data, provide comprehensive UX feedback following the specified format, focusing on the functionality that was tested: "#{@goal}".

      #{screenshot_base64 ? "NOTE: A screenshot is provided separately for visual analysis." : ""}
    PROMPT

    prompt
  end

  def parse_feedback(feedback_text)
    summary = extract_section(feedback_text, "SUMMARY")
    strengths = extract_list_items(feedback_text, "STRENGTHS")
    issues = extract_list_items(feedback_text, "ISSUES")
    recommendations = extract_list_items(feedback_text, "RECOMMENDATIONS")
    principles = extract_list_items(feedback_text, "PRINCIPLES_REFERENCED")

    {
      summary: summary || "No summary provided",
      strengths: strengths || [],
      issues: issues || [],
      recommendations: recommendations || [],
      principles_referenced: principles || []
    }
  end

  def extract_section(text, section_name)
    pattern = /#{section_name}:\s*(.+?)(?=\n[A-Z_]+:|$)/mi
    match = text.match(pattern)
    match ? match[1].strip : nil
  end

  def extract_list_items(text, section_name)
    section = extract_section(text, section_name)
    return [] unless section

    items = section.split(/\n(?=-|\d+\.)/).map(&:strip).reject(&:empty?)
    items.map { |item| item.sub(/^[-•*]\s*/, "").sub(/^\d+\.\s*/, "") }
  end

  def capture_final_screenshot
    return nil unless @audit

    last_step = @audit.audit_steps.order(:step_number).last
    last_step&.screenshot_base64
  rescue => e
    log("⚠️ Could not capture final screenshot: #{e.message}", type: :warning)
    nil
  end

  def capture_page_content
    return "Page content unavailable" unless @audit

    last_step = @audit.audit_steps.order(:step_number).last
    dom_snapshot = last_step&.dom_snapshot
    
    if dom_snapshot
      begin
        parsed = JSON.parse(dom_snapshot)
        parsed.is_a?(Array) ? parsed.join("\n") : dom_snapshot
      rescue JSON::ParserError
        dom_snapshot
      end
    else
      "DOM snapshot unavailable"
    end
  rescue => e
    log("⚠️ Could not capture page content: #{e.message}", type: :warning)
    "Page content unavailable"
  end

  def log(message, type: :info)
    return unless @audit

    emoji = case type
    when :success then "✅"
    when :error then "❌"
    when :warning then "⚠️"
    when :info then "ℹ️"
    else ""
    end

    formatted_message = "<div class='log-line log-#{type}'>[UX Feedback] #{ERB::Util.html_escape(message)}</div>"

    Turbo::StreamsChannel.broadcast_append_to(
      @audit,
      target: "mission_logs",
      html: formatted_message
    )

    puts "[UX Feedback] #{emoji} #{message}"
  end
end


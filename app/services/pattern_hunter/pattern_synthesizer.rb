require_relative "content_parser"

module PatternHunter
  class PatternSynthesizer
    def initialize(topic, urls)
      @topic = topic
      @urls = urls
      @client = OpenAIClient.client
    end

    def synthesize
      parsed_contents = fetch_and_parse_urls
      return { error: "Failed to parse any URLs" } if parsed_contents.empty?

      pattern_data = extract_pattern(parsed_contents)
      return { error: "Failed to extract pattern" } if pattern_data.nil?

      save_pattern(pattern_data, parsed_contents)
    end

    private

    def fetch_and_parse_urls
      @urls.map do |url|
        parser = ContentParser.new(url)
        result = parser.parse
        result unless result[:error]
      end.compact
    end

    def extract_pattern(parsed_contents)
      combined_text = parsed_contents.map do |content|
        "=== #{content[:title]} ===\n#{content[:body]}\n\n"
      end.join

      prompt = <<~PROMPT
        You are a UX pattern recognition expert. Analyze the following tutorials about "#{@topic}" and extract a reusable UI pattern.

        TUTORIALS:
        #{combined_text}

        TASK:
        Extract the common UI pattern across these tutorials. Focus on:
        1. HTML structure (tags, ARIA roles, common attributes)
        2. Class naming conventions
        3. Visual and interaction patterns

        TECH LITERACY ANALYSIS:
        For each pattern, categorize cues by tech literacy:
        - **Explicit Cues** (Low Tech Literacy): Text labels, visible words that novice users rely on (e.g., "Menu", "Sign In", "Cart")
        - **Implicit Cues** (High Tech Literacy): Icons, symbols, patterns that require familiarity (e.g., "☰", "fa-bars", "three horizontal lines")

        Return JSON in this exact format:
        {
          "name": "Pattern Name (e.g., 'Hamburger Menu')",
          "category": "Category (e.g., 'Navigation', 'Forms', 'Authentication')",
          "structure_markers": {
            "tags": ["button", "nav"],
            "roles": ["navigation", "button"],
            "classes": ["menu-toggle", "hamburger"]
          },
          "literacy_cues": {
            "explicit": ["Menu", "Navigation"],
            "implicit": ["☰", "fa-bars", "icon-menu"]
          },
          "detection_rules": "Natural language description: Look for a button element with navigation role, typically containing three horizontal lines or bars icon. Often labeled with 'Menu' or just an icon. Usually positioned in top-left or top-right of header."
        }

        Be specific and practical. Focus on patterns that can be detected in DOM structure.
      PROMPT

      response = @client.chat(
        parameters: {
          model: "gpt-4o",
          messages: [
            { role: "system", content: "You are a UX pattern recognition expert specializing in accessible web design." },
            { role: "user", content: prompt }
          ],
          response_format: { type: "json_object" },
          temperature: 0.3
        }
      )

      JSON.parse(response.dig("choices", 0, "message", "content"))
    rescue StandardError => e
      Rails.logger.error("PatternSynthesizer error: #{e.message}")
      nil
    end

    def save_pattern(pattern_data, parsed_contents)
      ui_pattern = UiPattern.create!(
        name: pattern_data["name"],
        category: pattern_data["category"],
        structure_markers: pattern_data["structure_markers"],
        literacy_cues: pattern_data["literacy_cues"],
        detection_rules: pattern_data["detection_rules"]
      )

      parsed_contents.each do |content|
        ui_pattern.pattern_sources.create!(
          url: content[:url],
          title: content[:title],
          scraped_at: Time.current
        )
      end

      { success: true, pattern: ui_pattern }
    rescue StandardError => e
      { error: e.message }
    end
  end
end





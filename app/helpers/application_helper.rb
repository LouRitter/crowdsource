module ApplicationHelper
  def persona_thumbnail(persona_key)
    persona = AgentPersona.new(persona_key.to_sym)
    
    # Define persona icons and colors
    persona_config = {
      'average_joe' => { icon: 'user', color: 'bg-blue-500', name: 'Average Andy' },
      'boomer' => { icon: 'users', color: 'bg-purple-500', name: 'Boomer' },
      'zoomer_hacker' => { icon: 'code', color: 'bg-green-500', name: 'Eliza (QA Engineer)' },
      'ux_feedback_agent' => { icon: 'palette', color: 'bg-pink-500', name: 'UX Feedback Agent' }
    }
    
    config = persona_config[persona_key.to_s] || persona_config['average_joe']
    
    content_tag(:span, class: "inline-flex items-center justify-center w-8 h-8 #{config[:color]} rounded-full text-white shadow-lg animate-pulse") do
      content_tag(:i, '', 'data-lucide': config[:icon], class: 'w-4 h-4')
    end
  end
  
  def persona_preview_html(persona_key)
    persona = AgentPersona.new(persona_key.to_sym)
    
    persona_config = {
      'average_joe' => { icon: 'user', gradient: 'from-blue-500 to-blue-600', name: 'Average Andy', desc: 'Standard user' },
      'boomer' => { icon: 'users', gradient: 'from-purple-500 to-purple-600', name: 'Boomer', desc: 'Low tech literacy' },
      'zoomer_hacker' => { icon: 'code', gradient: 'from-green-500 to-green-600', name: 'Eliza (QA Engineer)', desc: 'High tech literacy' },
      'ux_feedback_agent' => { icon: 'palette', gradient: 'from-pink-500 to-pink-600', name: 'UX Feedback Agent', desc: 'UX analysis expert' }
    }
    
    config = persona_config[persona_key.to_s] || persona_config['average_joe']
    
    content_tag(:div, class: "persona-preview-card bg-gradient-to-br #{config[:gradient]} rounded-xl p-4 text-white shadow-lg hover:shadow-xl transition-all duration-300 transform hover:scale-105 cursor-pointer border-2 border-transparent hover:border-white/50", 
                data: { persona: persona_key, 
                        tech_literacy: persona.tech_literacy,
                        patience: persona.patience_level } ) do
      content_tag(:div, class: 'flex items-center gap-3') do
        content_tag(:div, class: 'bg-white/20 backdrop-blur-sm rounded-full p-3') do
          content_tag(:i, '', 'data-lucide': config[:icon], class: 'w-6 h-6')
        end +
        content_tag(:div) do
          content_tag(:div, config[:name], class: 'font-bold text-lg') +
          content_tag(:div, config[:desc], class: 'text-sm opacity-90') +
          content_tag(:div, class: 'mt-2 flex gap-2 text-xs') do
            content_tag(:span, "Tech: #{persona.tech_literacy}/10", class: 'bg-white/20 px-2 py-1 rounded') +
            content_tag(:span, "Patience: #{persona.patience_level}/10", class: 'bg-white/20 px-2 py-1 rounded')
          end
        end
      end
    end
  end
  
  def format_user_friendly_thought(thought, persona_key)
    return "Thinking about what to do next..." if thought.blank?
    
    # Start with the original thought
    formatted = thought.dup
    
    # Remove technical jargon and element IDs
    formatted.gsub!(/element_\d+/i, 'this element')
    formatted.gsub!(/element_id[=:]\s*[\w_]+/i, '')
    formatted.gsub!(/\[element_\d+\]/i, '')
    formatted.gsub!(/selector[=:]\s*[^\s,)]+/i, '')
    formatted.gsub!(/parameters[=:]\s*\{[^\}]*\}/i, '')
    formatted.gsub!(/\{.*?\}/, '') # Remove JSON objects
    
    # Replace technical terms with conversational ones
    replacements = {
      /I need to click on/i => 'I\'ll click on',
      /I should click/i => 'I\'ll click',
      /I will click/i => 'I\'ll click',
      /I'm going to click/i => 'I\'ll click',
      /I need to type/i => 'I\'ll type',
      /I should type/i => 'I\'ll type',
      /I will type/i => 'I\'ll type',
      /navigate to/i => 'go to',
      /search for/i => 'search for',
      /looking for/i => 'looking for',
      /find/i => 'find',
      /the element/i => 'the button',
      /an element/i => 'a button',
      /this element/i => 'this button',
      /DOM/i => 'page',
      /screenshot/i => 'the page',
      /detect/i => 'see',
      /execute/i => 'do',
      /perform/i => 'do',
      /action/i => 'step'
    }
    
    replacements.each do |pattern, replacement|
      formatted.gsub!(pattern, replacement)
    end
    
    # Remove quotes and brackets that are artifacts
    formatted.gsub!(/["'`]/, '')
    formatted.gsub!(/\[|\]/, '')
    
    # Clean up multiple spaces and line breaks
    formatted.gsub!(/\s+/, ' ')
    formatted.gsub!(/\n+/, ' ')
    
    # Make it more conversational
    formatted = formatted.strip
    
    # Remove leading "I" repetition
    formatted.gsub!(/^I\s+I\s+/, 'I ')
    
    # Capitalize first letter properly
    formatted = formatted.strip
    if formatted.match?(/^[a-z]/)
      formatted = formatted.capitalize
    end
    
    # Ensure it ends with proper punctuation
    formatted += '.' unless formatted.match?(/[.!?]$/)
    
    # Make first person if it's not already
    unless formatted.match?(/^I\s+/i)
      formatted = "I #{formatted.downcase}" unless formatted.start_with?(/^(The|There|This|It|A|An)\s+/i)
    end
    
    # Limit length for chat bubbles
    if formatted.length > 250
      # Try to cut at a sentence boundary
      cut_point = formatted[0..247].rindex(/[.!?]\s+/)
      if cut_point
        formatted = formatted[0..cut_point] + '..'
      else
        formatted = formatted[0..247] + '...'
      end
    end
    
    formatted
  end
  
  def format_action_for_chat(tool_used)
    case tool_used&.downcase
    when 'click'
      'Clicked'
    when 'type', 'type_text'
      'Typed'
    when 'navigate'
      'Navigated to'
    when 'read_screen'
      'Looked at the page'
    else
      tool_used&.humanize || 'Performed action'
    end
  end
end

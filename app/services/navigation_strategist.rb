class NavigationStrategist
  def initialize(current_url:, history:, persona:, dom_elements: [])
    @current_url = current_url
    @history = history
    @persona = persona
    @dom_elements = dom_elements
  end

  def analyze
    stuck_state = detect_stuck
    suggestions = generate_suggestions if stuck_state
    recovery_actions = generate_recovery_actions if stuck_state

    {
      stuck: stuck_state,
      suggestions: suggestions || [],
      recovery_actions: recovery_actions || []
    }
  end

  private

  def detect_stuck
    return false if @history.length < 2

    last_steps = @history.last(2)
    url_unchanged = last_steps.all? { |step| step[:url] == @current_url }

    url_unchanged
  end

  def generate_suggestions
    suggestions = []
    tech_literacy = @persona.tech_literacy

    prominent_unused = find_prominent_unused_elements
    if prominent_unused.any?
      elem = prominent_unused.first
      suggestions << "HINT: #{elem[:element_id]} is a prominent element you haven't interacted with yet. Consider if it might help achieve your goal."
    end

    home_element = find_home_element
    if home_element && tech_literacy < 5
      suggestions << "HINT: If you're lost, try clicking the Home logo at #{home_element} to start over."
    end

    if tech_literacy >= 8 && suggestions.empty?
      suggestions << "HINT: Consider manipulating the URL directly (e.g., changing page numbers or filters in the query string)."
    end

    suggestions
  end

  def generate_recovery_actions
    actions = []
    tech_literacy = @persona.tech_literacy

    if tech_literacy < 3
      actions << "Look for the largest logo or 'Home' link at the top of the page"
      actions << "Look for a magnifying glass icon (🔍) or text that says 'Search'"
      actions << "Look for 'Help' or 'Contact' links"
      actions << "Avoid trying to construct URLs manually"
    elsif tech_literacy >= 8
      actions << "Try manipulating the URL directly (change page numbers, modify filters)"
      actions << "Look for a sitemap link (usually in the footer)"
      actions << "Check for hidden navigation in the page source"
      actions << "Try using site search operators in the URL"
    else
      actions << "Try using the search feature if available"
      actions << "Look for breadcrumb navigation"
      actions << "Explore expandable menus you haven't tried yet"
      actions << "Check the footer for additional navigation options"
    end

    actions
  end

  def find_prominent_unused_elements
    prominent_elements = []
    
    @dom_elements.each do |element|
      parts = element.split(' | ')
      element_id = parts.first
      
      is_prominent = parts.any? { |p| p == "prominent" }
      is_large_size = parts.any? { |p| p.include?("element-size=\"large\"") }
      
      if is_prominent || is_large_size
        prominent_elements << { element_id: element_id, element: element }
      end
    end
    
    prominent_elements
  end

  def find_home_element
    home_patterns = ['home', 'logo', 'brand']
    
    @dom_elements.each do |element|
      element_lower = element.downcase
      if home_patterns.any? { |pattern| element_lower.include?(pattern) }
        parts = element.split(' | ')
        element_id = parts.first
        semantic_parent = parts.find { |p| p.include?('semantic-parent=') }
        
        if semantic_parent&.include?('header') || semantic_parent&.include?('nav')
          return element_id if element_id
        end
      end
    end

    nil
  end
end


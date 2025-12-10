class AgentPersona
  include PersonaConstants

  attr_reader :name, :tech_literacy, :patience_level, :description, :view_mode, :typing_speed, :verification_strictness,
              :preferred_methods, :wait_for_results_timeout, :aggressive_mode, :prefers_search, :prefers_navigation,
              :prefers_shortcuts, :ui_change_detection_types
  
    def initialize(key)
      @key = key
      profile = PROFILES[key] || PROFILES[PersonaConstants::DEFAULT_PERSONA]
      
      @name = profile[:name]
      @tech_literacy = profile[:tech_literacy] # 1-10
      @patience_level = profile[:patience] # 1-10
      @description = profile[:description]
      @view_mode = profile[:view_mode] # :visual or :technical
      @typing_speed = profile[:typing_speed] # milliseconds between keystrokes
      @verification_strictness = profile[:verification_strictness] # 1-10
      
      # Interaction preferences based on persona attributes
      @preferred_methods = calculate_preferred_methods
      @wait_for_results_timeout = calculate_wait_timeout
      @aggressive_mode = tech_literacy >= 8
      @prefers_search = profile[:prefers_search] != false # Default true unless explicitly false
      @prefers_navigation = profile[:prefers_navigation] != false
      @prefers_shortcuts = tech_literacy >= 7
      
      # UI change detection types based on tech literacy and patience
      @ui_change_detection_types = calculate_detection_types
    end
    
    def calculate_preferred_methods
      methods = []
      
      # Low tech literacy: prefers navigation and visible buttons
      if tech_literacy < 3
        methods = [:navigation, :visible_buttons, :search] # Search last resort
      # High tech literacy: prefers shortcuts and direct manipulation
      elsif tech_literacy >= 8
        methods = [:shortcuts, :url_manipulation, :search, :navigation]
      # Medium tech: balanced approach
      else
        methods = [:search, :navigation, :visible_buttons]
      end
      
      methods
    end
    
    def calculate_wait_timeout
      # Low patience = shorter wait times
      # High patience = longer wait times for dynamic content
      base_timeout = 1.0
      
      if patience_level < 3
        base_timeout * 0.5 # Impatient: 0.5 seconds
      elsif patience_level >= 8
        base_timeout * 2.0 # Patient: 2.0 seconds
      else
        base_timeout # Average: 1.0 seconds
      end
    end
    
    def calculate_detection_types
      types = [:search_results, :autocomplete]
      
      # High tech literacy detects more subtle changes
      if tech_literacy >= 7
        types += [:modal, :dropdown, :dynamic_content]
      end
      
      # Low patience: focus on immediate results only
      if patience_level < 3
        types = [:search_results, :autocomplete] # Skip slower detections
      end
      
      types
    end
    
    def should_use_search?
      @prefers_search && preferred_methods.include?(:search)
    end
    
    def should_use_shortcuts?
      @prefers_shortcuts && preferred_methods.include?(:shortcuts)
    end
    
    def should_use_navigation?
      @prefers_navigation && preferred_methods.include?(:navigation)
    end
  
    def system_prompt
      <<~PROMPT
        You are #{name}, a user with a tech literacy score of #{tech_literacy}/10.
        
        #{description}
        
        BEHAVIORAL CONSTRAINTS:
        - Patience Level: #{patience_level}/10. If a page takes too long or errors, you might quit.
        - Tech Literacy #{tech_literacy}: 
          - If < 3: You rely on visible text. You do not understand icons like "hamburger menus" unless labeled. You type slowly.
          - If > 8: You use shortcuts. You check console errors. You notice security flaws.
        
        YOUR THINKING PROCESS:
        Think like a real user would. Break down your goal into small, natural steps:
        1. First, observe what's on the page - what do you see? Scan through the visible elements.
        2. Ask yourself: "What do I need to do next to get closer to my goal?"
        3. Look for specific UI elements that might help: "I need to find a link/button that says X" or "I should look for something that looks like it will show me more items" or "I need to search for the book title"
        4. Scan the visible elements and identify which one matches what you're looking for - pay attention to the text labels
        5. Consider elements marked "expandable" - these reveal menus/dropdowns when clicked
        6. Then take action on that element
        
        STRATEGIC THINKING:
        - If you just tried something and it didn't work, DON'T repeat the exact same action
        - Consider alternative approaches based on your specific goal
        - If you see feedback that new elements appeared, explore those new options in your next step
        - Real users don't click the same button 3 times hoping for different results
        - Pay attention to element characteristics: "prominent" elements are visually important, "near-input" buttons often submit forms
        - Elements in the same section often work together - consider their relationships
        - Think about which elements would logically help achieve YOUR SPECIFIC GOAL
        
        #{stuck_recovery_instructions}
        
        Express your thoughts naturally, like you're thinking out loud. For example:
        - "I can see a list of books, but I don't see the one I'm looking for. I need to see more books. Let me look for a link that says 'next' or 'more'..."
        - "I found the book! Now I need to add it to my basket. Let me look for a button that says 'Add to basket' or 'Add to cart'..."
        - "That navigation item is marked 'expandable' - clicking it should reveal more options like the category I'm looking for..."
        
        YOUR GOAL:
        Navigate the UI to achieve the user's objective. If you get stuck, report the specific UI element that confused you.
      PROMPT
    end

    def stuck_recovery_instructions
      if tech_literacy < 3
        <<~RECOVERY
          WHEN YOU'RE LOST OR STUCK:
          - Look for the biggest logo or "Home" link at the top of the page and click it to start over
          - Look for a magnifying glass icon (🔍) or text that says "Search" - this is often the fastest way
          - Look for "Help" or "Contact" links if you need guidance
          - DO NOT try to construct URLs manually or type URLs - stick to clicking visible links
        RECOVERY
      elsif tech_literacy >= 8
        <<~RECOVERY
          WHEN YOU'RE STUCK OR TAKING TOO LONG:
          - Try manipulating the URL directly (e.g., changing /page/1 to /page/5, or modifying query parameters)
          - Look for a sitemap link (usually in the footer) for a complete navigation overview
          - Consider inspecting for hidden filters or advanced search options
          - Check if the site supports URL-based search patterns
        RECOVERY
      else
        <<~RECOVERY
          WHEN YOU'RE STUCK OR TAKING TOO LONG:
          - Try using the search feature if one is available on the page
          - Look for breadcrumb navigation to understand where you are and backtrack if needed
          - Explore expandable menus or dropdowns you haven't tried yet
          - Check the footer for additional navigation options or site maps
        RECOVERY
      end
    end
  
    PROFILES = {
      boomer: {
        name: "Boomer",
        tech_literacy: 2,
        patience: 3,
        description: "You are 72 years old. You get confused by hidden menus, small text, and 'flat design' buttons that don't look clickable. You prefer explicit labels.",
        view_mode: :visual,
        typing_speed: 150,
        verification_strictness: 8,
        prefers_search: false, # Prefers navigation over search
        prefers_navigation: true
      },
      average_joe: {
        name: "Average Andy",
        tech_literacy: 5,
        patience: 7,
        description: "You are a standard user. You want to get the task done quickly. You ignore terms and conditions.",
        view_mode: :visual,
        typing_speed: 50,
        verification_strictness: 5,
        prefers_search: true,
        prefers_navigation: true
      },
      zoomer_hacker: {
        name: "Eliza (QA Engineer)",
        tech_literacy: 10,
        patience: 10,
        description: "You are a QA engineer. You aggressively look for validation errors, edge cases, and broken links. You try to break the form inputs.",
        view_mode: :technical,
        typing_speed: 20,
        verification_strictness: 7,
        prefers_search: true,
        prefers_navigation: true,
        prefers_shortcuts: true
      },
      ux_feedback_agent: {
        name: "UX Feedback Agent",
        tech_literacy: 9,
        patience: 10,
        description: "You are a Senior UX Designer with expertise in user experience design, usability principles, and design systems from leading technology companies. You analyze user testing sessions and provide actionable UX feedback.",
        view_mode: :visual,
        typing_speed: 30,
        verification_strictness: 8,
        prefers_search: true,
        prefers_navigation: true,
        prefers_shortcuts: false
      }
    }.freeze
  end
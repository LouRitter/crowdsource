class MissionPlanner
  def initialize(mission_plan:, goal_analysis:)
    @mission_plan = mission_plan
    @goal_analysis = goal_analysis
  end

  def strategic_directive
    context = @mission_plan.strategic_context
    
    directive_parts = []
    
    # Phase-specific guidance
    case context[:current_phase]
    when :navigation
      directive_parts << navigation_guidance(context)
    when :search
      directive_parts << search_guidance(context)
    when :interaction
      directive_parts << interaction_guidance(context)
    when :extraction
      directive_parts << extraction_guidance(context)
    when :verification
      directive_parts << verification_guidance(context)
    end
    
    # Add pivot warning if needed
    if context[:should_pivot]
      directive_parts << pivot_warning(context)
    end
    
    # Add attempt tracking
    if context[:attempt_count] > 0
      directive_parts << attempt_status(context)
    end
    
    directive_parts.compact.join("\n\n")
  end

  def record_action(action:, success:, details: nil)
    strategy = determine_strategy_from_action(action)
    @mission_plan.record_attempt(strategy: strategy, success: success, details: details)
  end

  def should_pivot?
    @mission_plan.should_change_strategy?
  end

  def current_phase
    @mission_plan.current_phase
  end

  def alternative_strategies
    @mission_plan.suggest_alternative_strategy
  end

  private

  def navigation_guidance(context)
    guidance = "📍 NAVIGATION PHASE\n"
    guidance += "Goal: Navigate to the correct page/section to complete the task.\n"
    
    if context[:failed_strategies].include?(:menu_navigation)
      guidance += "⚠️ Menu navigation failed. Consider:\n"
      guidance += "- Look for footer links\n"
      guidance += "- Use search functionality\n"
      guidance += "- Check for breadcrumb navigation\n"
    end
    
    guidance
  end

  def search_guidance(context)
    guidance = "🔍 SEARCH PHASE\n"
    guidance += "Goal: Use search functionality to find the target content.\n"
    
    if context[:failed_strategies].include?(:search_input)
      guidance += "⚠️ Search input interaction failed. Try:\n"
      guidance += "- Use keyboard shortcut (Ctrl+K or /)\n"
      guidance += "- Look for alternative search locations (header vs footer)\n"
      guidance += "- Check for 'Search' links in navigation\n"
    end
    
    if context[:attempt_count] >= 3
      guidance += "\n🚨 CRITICAL: Search approach failing repeatedly.\n"
      guidance += "Consider bypassing search and using direct navigation:\n"
      guidance += "- Look for category links\n"
      guidance += "- Browse main navigation menus\n"
      guidance += "- Check popular/featured sections\n"
    end
    
    guidance
  end

  def interaction_guidance(context)
    guidance = "🖱️ INTERACTION PHASE\n"
    guidance += "Goal: Interact with the target element (click, type, submit).\n"
    
    if context[:failed_strategies].include?(:css_click)
      guidance += "⚠️ Standard click failed. System will try:\n"
      guidance += "- Coordinate-based clicking\n"
      guidance += "- JavaScript click injection\n"
      guidance += "- Keyboard navigation (Tab + Enter)\n"
    end
    
    guidance
  end

  def extraction_guidance(context)
    guidance = "📖 EXTRACTION PHASE\n"
    guidance += "Goal: Extract or read the required information.\n"
    guidance
  end

  def verification_guidance(context)
    guidance = "✅ VERIFICATION PHASE\n"
    guidance += "Goal: Confirm the task was completed successfully.\n"
    guidance += "Look for: success messages, confirmation pages, URL changes, cart updates.\n"
    guidance
  end

  def pivot_warning(context)
    alternatives = context[:alternative_strategies].first(3)
    
    warning = "🔄 STRATEGY PIVOT REQUIRED\n"
    warning += "Previous approaches have failed #{context[:attempt_count]} times.\n"
    warning += "Failed strategies: #{context[:failed_strategies].join(', ')}\n"
    warning += "\nRecommended alternatives:\n"
    alternatives.each_with_index do |alt, i|
      warning += "#{i + 1}. #{alt.to_s.titleize.gsub('_', ' ')}\n"
    end
    warning += "\nDO NOT repeat the same failing approach. Choose a different strategy."
    warning
  end

  def attempt_status(context)
    "📊 Attempt #{context[:attempt_count]} in #{context[:current_phase].to_s.titleize} phase"
  end

  def determine_strategy_from_action(action)
    case action[:tool]
    when 'click'
      if action[:selector]&.include?('coordinates')
        :coordinate_click
      elsif action[:selector]&.include?('search') || action[:selector]&.include?('nav')
        :menu_navigation
      else
        :css_click
      end
    when 'type'
      if action[:element_id]&.include?('search')
        :search_input
      else
        :form_input
      end
    when 'trigger_shortcut'
      :keyboard_shortcut
    when 'scroll'
      :scroll_navigation
    else
      :unknown
    end
  end
end


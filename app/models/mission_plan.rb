class MissionPlan
  PHASES = [:navigation, :search, :interaction, :extraction, :verification].freeze
  MAX_PHASE_ATTEMPTS = 3
  
  attr_reader :current_phase, :attempt_count, :strategies_tried, :phase_history

  def initialize(goal_analysis: nil)
    @current_phase = determine_initial_phase(goal_analysis)
    @attempt_count = 0
    @strategies_tried = []
    @phase_history = []
    @goal_analysis = goal_analysis
  end

  def record_attempt(strategy:, success:, details: nil)
    @attempt_count += 1
    @strategies_tried << {
      strategy: strategy,
      success: success,
      phase: @current_phase,
      attempt: @attempt_count,
      details: details,
      timestamp: Time.current
    }
    
    if success
      advance_phase if phase_complete?
    elsif should_change_strategy?
      suggest_alternative_strategy
    end
  end

  def should_change_strategy?
    recent_failures = @strategies_tried.last(MAX_PHASE_ATTEMPTS).select { |s| !s[:success] && s[:phase] == @current_phase }
    recent_failures.length >= MAX_PHASE_ATTEMPTS
  end

  def phase_complete?
    @strategies_tried.any? { |s| s[:success] && s[:phase] == @current_phase }
  end

  def advance_phase
    return if @current_phase == PHASES.last
    
    @phase_history << {
      phase: @current_phase,
      attempts: @attempt_count,
      strategies_used: @strategies_tried.select { |s| s[:phase] == @current_phase }
    }
    
    current_index = PHASES.index(@current_phase)
    @current_phase = PHASES[current_index + 1]
    @attempt_count = 0
  end

  def suggest_alternative_strategy
    failed_strategies = @strategies_tried.select { |s| !s[:success] && s[:phase] == @current_phase }.map { |s| s[:strategy] }
    
    case @current_phase
    when :navigation
      alternatives = [:direct_link, :menu_navigation, :search_navigation, :footer_links, :breadcrumbs]
    when :search
      alternatives = [:search_input, :keyboard_shortcut, :site_search_link, :google_site_search]
    when :interaction
      alternatives = [:css_click, :coordinate_click, :keyboard_enter, :form_submit]
    when :extraction
      alternatives = [:dom_read, :visual_read, :api_call]
    when :verification
      alternatives = [:url_check, :content_check, :visual_diff]
    else
      alternatives = []
    end
    
    alternatives - failed_strategies
  end

  def strategic_context
    failed_count = @strategies_tried.count { |s| !s[:success] && s[:phase] == @current_phase }
    failed_strategies = @strategies_tried.select { |s| !s[:success] && s[:phase] == @current_phase }.map { |s| s[:strategy] }
    alternatives = suggest_alternative_strategy
    
    {
      current_phase: @current_phase,
      attempt_count: @attempt_count,
      failed_strategies: failed_strategies,
      alternative_strategies: alternatives,
      should_pivot: should_change_strategy?,
      phase_history: @phase_history
    }
  end

  def to_directive
    context = strategic_context
    
    directive = "STRATEGIC CONTEXT:\n"
    directive += "- Current Phase: #{context[:current_phase].to_s.titleize}\n"
    directive += "- Attempts in this phase: #{context[:attempt_count]}\n"
    
    if context[:failed_strategies].any?
      directive += "- Failed approaches: #{context[:failed_strategies].join(', ')}\n"
    end
    
    if context[:should_pivot] && context[:alternative_strategies].any?
      directive += "- PIVOT REQUIRED: Previous approaches failed. Try: #{context[:alternative_strategies].first(3).join(', ')}\n"
    end
    
    directive
  end

  private

  def determine_initial_phase(goal_analysis)
    return :navigation unless goal_analysis
    
    goal_type = goal_analysis[:goal_type] || goal_analysis['goal_type']
    
    case goal_type
    when 'search', 'find_information'
      :search
    when 'form_submission', 'login'
      :interaction
    when 'e_commerce', 'add_to_cart'
      :navigation
    else
      :navigation
    end
  end
end


require "digest"
require "set"

class OrchestratorState
  MAX_ACTION_SEQUENCE_LENGTH = 10
  MAX_STATE_FINGERPRINTS = 50
  LOOP_DETECTION_WINDOW = 5
  MAX_ELEMENT_INTERACTIONS = 5  # Increased to allow filling multiple form fields
  MAX_URL_VISITS = 3

  def initialize(goal_breakdown:)
    @goal_breakdown = goal_breakdown
    @progress = {
      completed_major_goals: [],
      completed_minor_goals: [],
      overall_percentage: 0
    }
    @loop_prevention = {
      action_sequences: [],
      url_visits: {},
      element_interactions: {},
      state_fingerprints: []
    }
    @context = {
      discovered_search: false,
      menu_states: {},
      navigation_path: [],
      failed_element_ids: Set.new,
      filled_form_fields: Set.new,
      form_field_values: {},
      form_submission_attempted: false,
      captcha_error_detected: false,
      focused_input: nil,
      successfully_typed_fields: Set.new,  # Track fields we've successfully typed into
      nested_action_context: nil,  # Track if we're in a nested action (modal, dropdown, etc.)
      nested_action_depth: 0,  # How deep we are in nested actions
      nested_action_stack: [],  # Stack of nested action contexts
      nested_context_started_at: nil,  # When nested context was entered
      nested_context_steps: 0,  # Steps taken within nested context
      nested_context_dom_snapshot: nil,  # DOM state when nested context was entered
      nested_context_should_exit: false  # Flag set by visual detection when elements disappear
    }
    @goal_timings = {}
    @goal_attempts = {}
    @current_major_goal_id = goal_breakdown[:current_major_goal_id]
    @current_minor_goal_id = goal_breakdown[:current_minor_goal_id]
  end

  def record_action(action:, result:, url_before: nil, url_after: nil, element_id: nil, dom_hash: nil)
    action_signature = build_action_signature(action)
    
    @loop_prevention[:action_sequences] << {
      action: action_signature,
      element_id: element_id,
      url_before: url_before,
      url_after: url_after,
      timestamp: Time.current
    }
    
    @loop_prevention[:action_sequences].shift if @loop_prevention[:action_sequences].length > MAX_ACTION_SEQUENCE_LENGTH

    if url_after
      @loop_prevention[:url_visits][url_after] ||= 0
      @loop_prevention[:url_visits][url_after] += 1
    end

    if element_id
      @loop_prevention[:element_interactions][element_id] ||= 0
      @loop_prevention[:element_interactions][element_id] += 1
    end

    if dom_hash && url_after
      fingerprint = create_state_fingerprint(dom_hash, url_after, element_id)
      @loop_prevention[:state_fingerprints] << {
        fingerprint: fingerprint,
        timestamp: Time.current
      }
      @loop_prevention[:state_fingerprints].shift if @loop_prevention[:state_fingerprints].length > MAX_STATE_FINGERPRINTS
    end

    record_goal_attempt
  end

  def detect_loop?
    return true if detect_action_sequence_loop?
    return true if detect_url_loop?
    return true if detect_element_interaction_loop?
    return true if detect_state_fingerprint_loop?
    return true if detect_progress_stagnation?
    
    false
  end

  def get_loop_details
    details = []
    
    if detect_action_sequence_loop?
      details << { type: :action_sequence, description: "Repeating action sequence detected" }
    end
    
    if detect_url_loop?
      looping_urls = @loop_prevention[:url_visits].select { |_, count| count >= MAX_URL_VISITS }.keys
      details << { type: :url, description: "Visiting same URLs repeatedly: #{looping_urls.join(', ')}" }
    end
    
    if detect_element_interaction_loop?
      looping_elements = @loop_prevention[:element_interactions].select { |_, count| count >= MAX_ELEMENT_INTERACTIONS }.keys
      details << { type: :element, description: "Interacting with same elements repeatedly: #{looping_elements.join(', ')}" }
    end
    
    if detect_state_fingerprint_loop?
      details << { type: :state_fingerprint, description: "Same state fingerprint detected multiple times" }
    end
    
    if detect_progress_stagnation?
      details << { type: :progress_stagnation, description: "No progress on current goal after multiple attempts" }
    end
    
    details
  end

  def should_skip_action?(action:, element_id: nil, url: nil)
    action_signature = build_action_signature(action)
    
    # For form filling tasks, allow more interactions with different elements
    # Don't block typing into different form fields - that's legitimate progress
    tool = action.is_a?(Hash) ? (action[:tool] || action["tool"]) : action.to_s
    
    # Special handling for form filling: allow typing into multiple different fields
    if element_id && tool == "type"
      interaction_count = @loop_prevention[:element_interactions][element_id].to_i
      
      # If we've successfully typed into this field before, allow it again (might need to update)
      # But block if we've tried and failed 3+ times
      if @context[:successfully_typed_fields].include?(element_id)
        # Allow re-typing into successfully filled fields (might need to change value)
        return false
      end
      
      # For typing, only block if we've tried this specific element 5+ times without success
      # This allows filling multiple different form fields
      if interaction_count >= 5
        return true
      end
    elsif element_id && @loop_prevention[:element_interactions][element_id].to_i >= MAX_ELEMENT_INTERACTIONS
      # For other actions (click, etc.), use the standard limit
      return true
    end
    
    if url && @loop_prevention[:url_visits][url].to_i >= MAX_URL_VISITS
      return true
    end
    
    # Only skip failed elements for non-typing actions
    # Typing might work on a previously failed element if we're trying a different approach
    if element_id && @context[:failed_element_ids].include?(element_id) && tool != "type"
      return true
    end
    
    false
  end

  def get_progress
    total_major_goals = @goal_breakdown[:major_goals].length
    total_minor_goals = @goal_breakdown[:major_goals].sum { |mg| mg[:minor_goals].length }
    
    completed_major_count = @progress[:completed_major_goals].length
    completed_minor_count = @progress[:completed_minor_goals].length
    
    major_progress = total_major_goals > 0 ? (completed_major_count.to_f / total_major_goals * 100) : 0
    minor_progress = total_minor_goals > 0 ? (completed_minor_count.to_f / total_minor_goals * 100) : 0
    
    overall_percentage = total_major_goals > 0 && total_minor_goals > 0 ? 
      ((major_progress * 0.6) + (minor_progress * 0.4)) : 
      (major_progress + minor_progress) / 2
    
    @progress[:overall_percentage] = overall_percentage.round(1)
    
    {
      completed_major_goals: @progress[:completed_major_goals],
      completed_minor_goals: @progress[:completed_minor_goals],
      current_major_goal_id: @current_major_goal_id,
      current_minor_goal_id: @current_minor_goal_id,
      overall_percentage: @progress[:overall_percentage],
      major_progress: major_progress.round(1),
      minor_progress: minor_progress.round(1),
      total_major_goals: total_major_goals,
      total_minor_goals: total_minor_goals,
      completed_major_count: completed_major_count,
      completed_minor_count: completed_minor_count
    }
  end

  def get_progress_summary
    progress = get_progress
    current_major = get_current_major_goal
    current_minor = get_current_minor_goal
    
    summary = "Progress: #{progress[:overall_percentage]}% complete\n"
    summary += "  Major Goals: #{progress[:completed_major_count]}/#{progress[:total_major_goals]} completed\n"
    summary += "  Minor Goals: #{progress[:completed_minor_count]}/#{progress[:total_minor_goals]} completed\n"
    
    if current_major
      summary += "\nCurrent Major Goal: #{current_major[:description]}\n"
    end
    
    if current_minor
      summary += "Current Minor Goal: #{current_minor[:description]}\n"
    end
    
    summary
  end

  def get_next_goal
    current_major = get_current_major_goal
    return nil unless current_major
    
    pending_minors = current_major[:minor_goals].select do |mg|
      mg[:status] == :pending && 
      dependencies_satisfied?(mg, current_major[:minor_goals])
    end
    
    if pending_minors.any?
      next_minor = pending_minors.first
      @current_minor_goal_id = next_minor[:id]
      return { major: current_major, minor: next_minor }
    end
    
    nil
  end

  def complete_minor_goal(goal_id)
    minor_goal = find_minor_goal(goal_id)
    return false unless minor_goal
    
    minor_goal[:status] = :completed
    @progress[:completed_minor_goals] << goal_id unless @progress[:completed_minor_goals].include?(goal_id)
    
    current_major = get_current_major_goal
    return false unless current_major
    
    all_minors_complete = current_major[:minor_goals].all? { |mg| mg[:status] == :completed }
    
    if all_minors_complete
      complete_major_goal(current_major[:id])
    end
    
    true
  end

  def complete_major_goal(goal_id)
    major_goal = find_major_goal(goal_id)
    return false unless major_goal
    
    major_goal[:status] = :completed
    @progress[:completed_major_goals] << goal_id unless @progress[:completed_major_goals].include?(goal_id)
    
    next_major = @goal_breakdown[:major_goals].find { |mg| mg[:status] == :pending }
    
    if next_major
      @current_major_goal_id = next_major[:id]
      if next_major[:minor_goals].any?
        @current_minor_goal_id = next_major[:minor_goals].first[:id]
      else
        @current_minor_goal_id = nil
      end
    else
      @current_major_goal_id = nil
      @current_minor_goal_id = nil
    end
    
    true
  end

  def get_current_major_goal
    return nil unless @current_major_goal_id
    find_major_goal(@current_major_goal_id)
  end

  def get_current_minor_goal
    return nil unless @current_minor_goal_id
    find_minor_goal(@current_minor_goal_id)
  end

  def mark_element_failed(element_id)
    @context[:failed_element_ids] << element_id
  end

  def context
    @context
  end

  def goal_breakdown
    @goal_breakdown
  end

  def reset_loop_prevention_for_url(url)
    @loop_prevention[:url_visits].delete(url)
  end

  def reset_loop_prevention_for_element(element_id)
    @loop_prevention[:element_interactions].delete(element_id)
  end

  def nested_context_timed_out?
    return false unless @context[:nested_action_context]
    @context[:nested_context_steps] >= 10
  end

  def increment_nested_context_steps
    return unless @context[:nested_action_context]
    @context[:nested_context_steps] += 1
  end

  def reset_nested_context_tracking
    @context[:nested_context_started_at] = nil
    @context[:nested_context_steps] = 0
    @context[:nested_context_dom_snapshot] = nil
    @context[:nested_context_should_exit] = false
  end

  private

  def build_action_signature(action)
    if action.is_a?(Hash)
      "#{action[:tool] || action['tool']}_#{action[:element_id] || action['element_id'] || 'unknown'}"
    else
      action.to_s
    end
  end

  def create_state_fingerprint(dom_hash, url, element_id)
    content = "#{dom_hash}_#{url}_#{element_id || 'none'}"
    Digest::SHA256.hexdigest(content)
  end

  def detect_action_sequence_loop?
    sequences = @loop_prevention[:action_sequences]
    return false if sequences.length < LOOP_DETECTION_WINDOW
    
    recent = sequences.last(LOOP_DETECTION_WINDOW)
    
    # Check for exact action+element repetition
    if recent.length >= 3
      last_three = recent.last(3).map { |s| "#{s[:action]}_#{s[:element_id]}" }
      return true if last_three.uniq.length == 1
    end
    
    if recent.length >= 4
      last_four = recent.last(4).map { |s| "#{s[:action]}_#{s[:element_id]}" }
      return true if last_four.uniq.length <= 2
    end
    
    # Check for action-only repetition (same action type repeatedly)
    action_only = recent.last(LOOP_DETECTION_WINDOW).map { |s| s[:action] }
    if action_only.length >= 4
      last_four_actions = action_only.last(4)
      return true if last_four_actions.uniq.length <= 2
    end
    
    false
  end

  def detect_url_loop?
    @loop_prevention[:url_visits].any? { |_, count| count >= MAX_URL_VISITS }
  end

  def detect_element_interaction_loop?
    @loop_prevention[:element_interactions].any? { |_, count| count >= MAX_ELEMENT_INTERACTIONS }
  end

  def detect_state_fingerprint_loop?
    fingerprints = @loop_prevention[:state_fingerprints]
    return false if fingerprints.length < 3
    
    recent_fingerprints = fingerprints.last(5).map { |f| f[:fingerprint] }
    recent_fingerprints.uniq.length < recent_fingerprints.length
  end

  def detect_progress_stagnation?
    current_minor = get_current_minor_goal
    return false unless current_minor
    
    attempts = @goal_attempts[@current_minor_goal_id] || 0
    
    # Also check if we've been trying the same actions repeatedly
    recent_sequences = @loop_prevention[:action_sequences].last(5)
    if recent_sequences.length >= 3
      unique_actions = recent_sequences.map { |s| "#{s[:action]}_#{s[:element_id]}" }.uniq.length
      # If we've tried 3+ times but only 1-2 unique actions, we're stuck
      if attempts >= 3 && unique_actions <= 2
        return true
      end
    end
    
    attempts >= 5 && current_minor[:status] == :pending
  end

  def record_goal_attempt
    goal_id = @current_minor_goal_id || @current_major_goal_id
    return unless goal_id
    
    @goal_attempts[goal_id] ||= 0
    @goal_attempts[goal_id] += 1
  end

  def find_major_goal(goal_id)
    @goal_breakdown[:major_goals].find { |mg| mg[:id] == goal_id }
  end

  def find_minor_goal(goal_id)
    @goal_breakdown[:major_goals].each do |mg|
      minor = mg[:minor_goals].find { |mig| mig[:id] == goal_id }
      return minor if minor
    end
    nil
  end

  def dependencies_satisfied?(minor_goal, all_minors)
    return true if minor_goal[:depends_on].empty?
    
    minor_goal[:depends_on].all? do |dep_id|
      dep_minor = all_minors.find { |m| m[:id] == dep_id }
      dep_minor && dep_minor[:status] == :completed
    end
  end
end


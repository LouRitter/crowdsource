require "openai"
require "json"
require "uri"
require "erb"
require "set"

# Explicitly require verification classes
require_relative "verification"
require_relative "verification/base_strategy"
require_relative "verification/ai_strategy"
require_relative "verification/ecommerce_strategy"
require_relative "verification/form_strategy"
require_relative "goal_analyzer"
require_relative "completion_validator"
require_relative "navigation_strategist"
require_relative "visual_element_detection_service"
require_relative "mission_planner"
require_relative "ui_change_detector"
require_relative "orchestrator_state"
require_relative "ux_feedback_service"
require_relative "../models/task_context"
require_relative "../models/mission_plan"

class AgentRunner
  include AuditStatuses
  include CompletionStatuses
  include PersonaConstants

  MAX_STEPS = 10

  def initialize(audit_record: nil, url: nil, goal: nil, persona_key: PersonaConstants::DEFAULT_PERSONA)
    # Support both initialization methods: with audit_record or with direct parameters
    if audit_record
      @audit = audit_record
      @url = @audit.url
      @goal = @audit.goal
      @persona_key = @audit.persona_key.to_sym
    else
      @audit = nil
      @url = url
      @goal = goal
      @persona_key = persona_key
    end
    
    raise ArgumentError, "url and goal are required" unless @url && @goal
    
    @persona = AgentPersona.new(@persona_key)
    @browser_service = BrowserService.new
    @history = []
    @client = OpenAIClient.client
    @element_map = {}
    @geometry_map = {}
    @previous_url = nil
    @action_history = []
    @steps = []
    @final_status = nil
    @expanded_elements = Set.new
    @url_history = []
    @suggestions = []
    @expanded_menus = Set.new
    @all_seen_elements = {}
      @context_memory = {
      discovered_search: false,
      menu_states: {},
      navigation_path: [],
      failed_element_ids: Set.new
    }
    
    @goal_analyzer = GoalAnalyzer.new(@goal)
    @goal_analysis = @goal_analyzer.analyze
    @goal_breakdown = @goal_analyzer.break_down_goal
    
    verification_strategy = select_verification_strategy(@goal_analysis)
    @task_context = TaskContext.new(
      goal: @goal,
      goal_analysis: @goal_analysis,
      verification_strategy: verification_strategy
    )
    
    @orchestrator_state = OrchestratorState.new(goal_breakdown: @goal_breakdown)
    
    @mission_plan = MissionPlan.new(goal_analysis: @goal_analysis)
    @mission_planner = MissionPlanner.new(mission_plan: @mission_plan, goal_analysis: @goal_analysis)
    @previous_screenshot = nil
    @previous_dom_hash = nil
    @forbidden_actions = []
    @previous_step_result = nil
    @form_submission_attempted = false
    @captcha_error_detected = false
  end

  def run
    puts "\n" + "═" * 80
    puts "🎯 AgentRunner#run called"
    puts "   Audit: #{@audit ? "ID=#{@audit.id}" : "nil"}"
    puts "   URL: #{@url}"
    puts "   Goal: #{@goal[0..60]}..."
    puts "═" * 80
    
    begin
      if @audit
        puts "📝 Updating audit status to 'running'..."
        @audit.update(status: AuditStatuses::RUNNING)
        puts "✅ Status updated"
      end
      
      puts "📡 Broadcasting initial status..."
      broadcast_status("Running...")
      
      # Send initial loading message immediately
      if @audit
        initial_message = "<div class='log-line log-info'>🚀 <strong>Audit starting...</strong></div>"
        Turbo::StreamsChannel.broadcast_append_to(
          @audit,
          target: "mission_logs",
          html: initial_message
        )
        
        # Show step indicator
        Turbo::StreamsChannel.broadcast_update_to(
          @audit,
          target: "current_step_indicator",
          html: "<div class='text-sm font-semibold text-blue-600 animate-pulse'>⏳ Initializing...</div>"
        )
      end
      
      puts "✅ Status broadcast sent"
    rescue => e
      puts "⚠️ Error in initial setup: #{e.message}"
      puts e.backtrace.first(3).join("\n")
      log("❌ Error starting audit: #{e.message}", type: :error) if @audit
    end
    
    puts "\n" + "═" * 80
    log("🤖 Initializing Agent: #{@persona.name}", type: :info)
    log("   Tech Literacy: #{@persona.tech_literacy}/10")
    log("   Patience: #{@persona.patience_level}/10")
    log("   View Mode: #{@persona.view_mode}")
    log("   Goal: #{@goal}")
    puts "═" * 80
    
    log("📋 Goal Breakdown:", type: :info)
    @goal_breakdown[:major_goals].each_with_index do |mg, idx|
      log("   Major Goal #{mg[:id]}: #{mg[:description]}", type: :info)
      mg[:minor_goals].each do |mig|
        log("     - Minor #{mig[:id]}: #{mig[:description]}", type: :info)
      end
    end
    
    log("🌐 Navigating to #{@url}...", type: :info)
    
    # Update indicator before navigation
    if @audit
      Turbo::StreamsChannel.broadcast_update_to(
        @audit,
        target: "current_step_indicator",
        html: "<div class='text-sm font-semibold text-blue-600'>🌐 Loading page...</div>"
      )
    end
    
    @browser_service.visit(@url)
    @previous_url = @browser_service.current_url
    log("✓ Page loaded successfully", type: :success)
    
    initial_progress = @orchestrator_state.get_progress
    log("📊 Initial Progress: #{initial_progress[:overall_percentage]}%", type: :info)
    log("🎯 Ready to begin execution...", type: :info)

    MAX_STEPS.times do |step|
      # Check if audit was cancelled
      if @audit && @audit.reload.cancelled?
        log("🛑 Audit was cancelled by user", type: :warning)
        @final_status = { status: AuditStatuses::CANCELLED, reason: "Audit was cancelled by user" }
        @audit.update(status: AuditStatuses::CANCELLED, final_result: @final_status)
        broadcast_status("Cancelled")
        # Break immediately - browser will be closed in ensure block
        break
      end
      
      current_step_number = step + 1
      puts "\n" + "─" * 80
      log("🔄 STEP #{current_step_number}/#{MAX_STEPS}", type: :info)
      
      # Broadcast current step indicator
      if @audit
        Turbo::StreamsChannel.broadcast_update_to(
          @audit,
          target: "current_step_indicator",
          html: "<div class='text-sm font-semibold text-blue-600'>🔄 Executing Step #{current_step_number}/#{MAX_STEPS}...</div>"
        )
      end
      
      puts "─" * 80

      # CRITICAL: Check if goal is already complete BEFORE starting this step
      # This prevents the agent from continuing after completion
      if @final_status && CompletionStatuses.completed?(@final_status[:status])
        log("✅ Goal already completed in previous step. Stopping execution.", type: :success)
        break
      end
      
      # Get current goal state - this updates based on completed goals from previous step
      # Refresh progress first to ensure we have latest state
      progress = @orchestrator_state.get_progress
      current_goal = @orchestrator_state.get_next_goal
      
      # If no current goal and all goals are complete, we're done
      if !current_goal && progress[:overall_percentage] >= 100
        log("🎉 All goals completed! Stopping execution.", type: :success)
        @final_status = {
          status: CompletionStatuses::COMPLETED,
          reason: "All goals have been completed",
          progress: progress
        }
        screenshot_base64 = begin
          @browser_service.screenshot_base64
        rescue => e
          nil
        end
        
        save_completion_step(
          current_url: @browser_service.current_url,
          screenshot_base64: screenshot_base64,
          reason: "All goals completed",
          step_number: step + 1
        )
        break
      end
      
      if current_goal
        current_major = current_goal[:major]
        current_minor = current_goal[:minor]
        log("🎯 Current Goal: Major #{current_major[:id]} - #{current_major[:description]}", type: :info)
        log("   Minor #{current_minor[:id]}: #{current_minor[:description]}", type: :info)
      else
        # No current goal - check if all goals are complete
        log("⚠️ No current goal available - checking if all goals are complete...", type: :warning)
        current_url = @browser_service.current_url
        screenshot_base64 = @browser_service.screenshot_base64 rescue nil
        
        # Check completion status
        if progress[:overall_percentage] >= 100 || check_goal_completion(current_url: current_url, screenshot_base64: screenshot_base64)
          log("✅ All goals are complete! Stopping execution.", type: :success)
          @final_status ||= {
            status: CompletionStatuses::COMPLETED,
            reason: "All goals have been completed",
            progress: progress
          }
          save_completion_step(current_url: current_url, screenshot_base64: screenshot_base64, reason: @final_status[:reason], step_number: step + 1)
          
          # Update audit status immediately
          if @audit
            @audit.update(status: AuditStatuses::COMPLETED, final_result: @final_status)
            broadcast_status("Completed")
          end
          
          break
        else
          log("⚠️ No current goal but not all goals complete - this may indicate a state issue", type: :warning)
        end
      end
      
      log("📊 Progress: #{progress[:overall_percentage]}% (#{progress[:completed_major_count]}/#{progress[:total_major_goals]} major, #{progress[:completed_minor_count]}/#{progress[:total_minor_goals]} minor)", type: :info)
      
      # Log loop prevention state for debugging
      if step > 0
        action_sequences = @orchestrator_state.instance_variable_get(:@loop_prevention)[:action_sequences] || []
        if action_sequences.length >= 3
          recent_actions = action_sequences.last(3).map { |s| "#{s[:action]}(#{s[:element_id]})" }.join(", ")
          log("🔄 Recent actions: #{recent_actions}", type: :info)
        end
      end

      current_url = @browser_service.current_url
      @url_history << { url: current_url, step: step }
      
      browser_instance = @browser_service.instance_variable_get(:@browser)
      
      # Check if there's already a focused input (e.g., search modal is open)
      # This helps when click opened a modal but DOM didn't detect the input
      focused_input = browser_instance.evaluate(<<~JAVASCRIPT)
        (function() {
          const active = document.activeElement;
          if (active && (active.tagName === 'INPUT' || active.tagName === 'TEXTAREA')) {
            const rect = active.getBoundingClientRect();
            const style = window.getComputedStyle(active);
            if (rect.width > 50 && rect.height > 10 && style.display !== 'none') {
              return {
                found: true,
                tagName: active.tagName,
                type: active.type || 'text',
                placeholder: active.placeholder || '',
                id: active.id || '',
                className: active.className || ''
              };
            }
          }
          return { found: false };
        })();
      JAVASCRIPT
      
      if focused_input && focused_input['found']
        log("📝 Detected focused #{focused_input['tagName']}: placeholder='#{focused_input['placeholder']}'", type: :info)
        # Add this to context so agent knows it can type directly
        @history << "IMPORTANT: There is a focused input field ready for typing. Use element_id 'focused_input' with TYPE action to enter your text."
        
        # Add the focused input as a special element
        @orchestrator_state.context[:focused_input] = focused_input
      end
      
      # Use refreshed DOM from previous step if available (e.g., after typing detected search results)
      # Otherwise, always use fresh DOM - bypass cache to ensure we see current page state
      if @previous_step_result && @previous_step_result[:refreshed_dom_elements] && @previous_step_result[:refreshed_dom_elements].any?
        log("🔄 Using refreshed DOM elements from previous step (#{@previous_step_result[:refreshed_dom_elements].length} elements)", type: :info)
        dom_elements = @previous_step_result[:refreshed_dom_elements]
        # Still need to update geometry_map and content_hash from fresh distillation
        result = DomDistiller.distill(browser_instance, use_cache: false)
        if result.is_a?(Hash)
          @geometry_map = result['geometry_map'] || result[:geometry_map] || @geometry_map
          @previous_dom_hash = result['content_hash'] || result[:content_hash] || @previous_dom_hash
        end
      else
        result = DomDistiller.distill(browser_instance, use_cache: false)
        
        # Handle debug output if present and extract geometry_map for coordinate clicking
        if result.is_a?(Hash)
          dom_elements = result['elements'] || result[:elements] || []
          @geometry_map = result['geometry_map'] || result[:geometry_map] || {}
          @previous_dom_hash = result['content_hash'] || result[:content_hash] || @previous_dom_hash
          debug_info = result['debug'] || result[:debug] || []
          
          if debug_info.any? && ENV['DEBUG_ELEMENTS']
            log("🔍 DOM DISTILLER DEBUG:", type: :info)
            debug_info.each do |info|
              log("   #{info.inspect}", type: :info)
            end
          end
        else
          dom_elements = result.is_a?(Array) ? result : []
          @geometry_map = {}
        end
      end
      
      log("📊 DOM captured #{dom_elements.length} elements", type: :info)
      
      @element_map = parse_dom_elements(dom_elements)
      
      # Always run read_screen (visual detection with OCR) on every step for maximum accuracy
      # This ensures we catch elements that DOM misses (canvas, Shadow DOM, dynamically loaded content)
      # read_screen uses both OCR and vision API to get the most complete picture
      log("👁️ Running read_screen (visual detection + OCR) on every step...", type: :info)
      
      begin
        visual_service = VisualElementDetectionService.new(@browser_service)
        # Use read_screen mode: both OCR and vision API for comprehensive detection
        visual_elements = visual_service.detect_elements(options: { use_ocr: true, use_vision_api: true })
        
        if visual_elements.any?
          existing_element_ids = dom_elements.map { |e| e.split(' | ').first }.to_set
          new_element_strings = []
          detected_texts = []
          
          visual_elements.each_with_index do |vis_el, idx|
            el_hash = vis_el.is_a?(Hash) ? vis_el : vis_el.to_h
            
            # Vision API returns 'type', not 'tag' - handle both
            element_type = el_hash[:type] || el_hash['type'] || el_hash[:tag] || el_hash['tag'] || 'element'
            text = el_hash[:text] || el_hash['text'] || ''
            selector = el_hash[:selector] || el_hash['selector']
            detection_method = el_hash[:detection_method] || el_hash['detection_method'] || 'vision_api'
            position = el_hash[:position] || el_hash['position'] || {}
            purpose = el_hash[:purpose] || el_hash['purpose'] || ''
            
            detected_texts << text.strip if text.strip.length > 0
            
            # Map Vision API types to HTML tags
            tag = case element_type.to_s.downcase
            when 'input', 'search_input', 'text_input'
              'input'
            when 'button', 'submit'
              'button'
            when 'link'
              'a'
            when 'dropdown', 'select'
              'select'
            else
              element_type.to_s.downcase
            end
            
            # Build selector from position if not provided
            if selector.nil? || selector.empty?
              if position.is_a?(Hash) && (position['x'] || position[:x])
                x = position['x'] || position[:x]
                y = position['y'] || position[:y]
                selector = "coordinates(#{x.to_i},#{y.to_i})"
              else
                selector = tag
              end
            end
            
            element_id = nil
            counter = 0
            loop do
              # Use more descriptive IDs for inputs
              base_id = if tag == 'input'
                "visual_input_#{idx}_#{counter}"
              else
                "visual_#{idx}_#{counter}"
              end
              unless existing_element_ids.include?(base_id)
                element_id = base_id
                existing_element_ids.add(base_id)
                break
              end
              counter += 1
            end
            
            detection_note = if detection_method == 'ocr'
              '[OCR Detected]'
            elsif detection_method == 'vision_api'
              '[Visual Detection]'
            else
              '[Visual Detection]'
            end
            
            # Add purpose/hint for inputs
            type_hint = if tag == 'input' && purpose.to_s.length > 0
              " | [#{purpose}]"
            elsif element_type.to_s.downcase.include?('search')
              " | [search input - type your query here]"
            else
              ""
            end
            
            element_string = "#{element_id} | #{tag} | #{selector} | \"#{text}\" | #{detection_note}#{type_hint}"
            new_element_strings << element_string
          end
          
          # Only add visual elements that aren't already in DOM (avoid duplicates)
          new_elements_to_add = new_element_strings.reject do |vis_el_str|
            vis_text = vis_el_str.split(' | ').find { |p| p.start_with?('"') }&.gsub('"', '') || ''
            dom_elements.any? do |dom_el_str|
              dom_text = dom_el_str.split(' | ').find { |p| p.start_with?('"') }&.gsub('"', '') || ''
              vis_text.length > 2 && dom_text.downcase.include?(vis_text.downcase)
            end
          end
          
          if new_elements_to_add.any?
            dom_elements.concat(new_elements_to_add)
            @element_map = parse_dom_elements(dom_elements)
            
            visual_summary = detected_texts.first(5).join("', '")
            log("✓ Visual analysis found #{new_elements_to_add.length} additional elements: '#{visual_summary}'", type: :success)
            
            if step == 0
              @history << "Visual detection found additional elements on page load: '#{visual_summary}'"
            elsif new_elements_to_add.length > 0
              @history << "Visual scan found #{new_elements_to_add.length} additional elements: '#{visual_summary}'"
            end
          else
            log("✓ Visual detection found elements but they're already in DOM", type: :info)
          end
        else
          if dom_elements.count < 5
            log("⚠️ Visual detection found no elements. Page may be completely blank.", type: :warning)
            @history << "⚠️ DOM is empty and visual analysis found no elements."
          else
            log("✓ Visual detection found no additional elements", type: :info)
          end
        end
      rescue => e
        log("⚠️ Automated visual detection failed: #{e.message}", type: :warning)
        if dom_elements.count < 5
          @history << "⚠️ DOM is empty but visual detection failed: #{e.message}"
        end
      end
      
      # Track all elements we've ever seen to persist ephemeral menu items
      dom_elements.each do |elem_str|
        elem_id = elem_str.split(' | ')[0]
        @all_seen_elements[elem_id] = elem_str unless @all_seen_elements[elem_id]
      end
      
      log("📊 Captured #{dom_elements.length} interactive elements", type: :info)
      input_count = dom_elements.count { |e| e.include?("| input ") || e.include?("| textarea ") }
      button_count = dom_elements.count { |e| e.include?("| button ") }
      link_count = dom_elements.count { |e| e.include?("| a ") }
      search_elements = dom_elements.select { |e| e.downcase.include?("search") || e.include?("[search") }
      log("   Inputs: #{input_count}, Buttons: #{button_count}, Links: #{link_count}, Search-related: #{search_elements.length}", type: :info)
      
      # Visual detection: Check if nested context elements are still visible in DOM
      # This helps detect when modals/dropdowns are closed even if exit detection didn't catch it
      if @orchestrator_state.context[:nested_action_context] && @orchestrator_state.context[:nested_action_depth] > 0
        nested_context = @orchestrator_state.context[:nested_action_context]
        revealed_elements = nested_context[:revealed_elements] || []
        if revealed_elements.any?
          current_element_ids = dom_elements.map { |e| e.split(' | ').first }.to_set
          revealed_still_present = revealed_elements.any? { |el_id| current_element_ids.include?(el_id) }
          
          unless revealed_still_present
            log("👁️ Visual detection: Nested context elements no longer visible - nested context likely closed", type: :info)
            # Mark for exit in the next action check
            @orchestrator_state.context[:nested_context_should_exit] = true
          end
        end
      end
      
      # Show ALL button selectors on first step to debug what's being captured
      if step == 1
        all_buttons = dom_elements.select { |e| e.include?("| button ") }
        log("   🔘 All #{all_buttons.length} buttons captured:", type: :info)
        all_buttons.each do |btn|
          parts = btn.split(' | ')
          log("      #{parts[0]} | #{parts[2]} | #{parts[3]}", type: :info)
        end
      end
      
      if search_elements.any? && !@orchestrator_state.context[:discovered_search]
        @orchestrator_state.context[:discovered_search] = true
        log("   🔍 Found search element(s): #{search_elements.first(3).map { |e| e.split('|')[0..3].join(' ') }.join(', ')}", type: :info)
      end

      if @orchestrator_state.detect_loop?
        loop_details = @orchestrator_state.get_loop_details
        log("⚠️ Loop detected: #{loop_details.map { |d| d[:description] }.join('; ')}", type: :warning)
        
        # When loop is detected, mark current approach as failed and suggest alternatives
        action_sequences = @orchestrator_state.instance_variable_get(:@loop_prevention)[:action_sequences]
        if action_sequences.any?
          last_action = action_sequences.last
          if last_action[:element_id]
            @orchestrator_state.mark_element_failed(last_action[:element_id])
            log("❌ Marking element #{last_action[:element_id]} as failed due to loop", type: :warning)
          end
        end
        
        # Add loop detection to history for context
        @history << "⚠️ LOOP DETECTED: #{loop_details.map { |d| d[:description] }.join('; ')}. You must try a completely different approach."
        
        # Check if agent is looking for something specific that isn't in DOM
        goal_lower = @goal.downcase
        action_sequences = @orchestrator_state.instance_variable_get(:@loop_prevention)[:action_sequences]
        has_searched = action_sequences.any? { |s| s[:action]&.include?('search') }
        has_read_screen = action_sequences.any? { |s| s[:action]&.include?('read_screen') }
        
        looking_for_search = goal_lower.include?('search') || goal_lower.include?('find') || has_searched
        looking_for_input = goal_lower.include?('type') || goal_lower.include?('enter') ||
                           dom_elements.none? { |e| e.include?('input') || e.include?('textarea') }
        
        # Note: read_screen already runs automatically on every step above
        # This section is kept for backward compatibility but is now redundant
        # since visual detection with OCR runs on every step
        if false && (looking_for_search || looking_for_input) && step >= 3 && !has_read_screen
          log("🔧 Auto-triggering read_screen since agent is stuck looking for search/input elements...", type: :info)
          
          begin
            visual_service = VisualElementDetectionService.new(@browser_service)
            visual_elements = visual_service.detect_elements(options: { use_ocr: true, use_vision_api: true })
            
            if visual_elements.any?
              existing_element_ids = dom_elements.map { |e| e.split(' | ').first }.to_set
              new_element_strings = []
              detected_texts = []
              
              visual_elements.each_with_index do |vis_el, idx|
                el_hash = vis_el.is_a?(Hash) ? vis_el : vis_el.to_h
                
                tag = el_hash[:tag] || el_hash['tag'] || 'element'
                text = el_hash[:text] || el_hash['text'] || ''
                selector = el_hash[:selector] || el_hash['selector']
                detection_method = el_hash[:detection_method] || el_hash['detection_method'] || 'ocr'
                
                detected_texts << text.strip if text.strip.length > 0
                
                if selector.nil? || selector.empty?
                  vis_pos = el_hash[:visual_position] || {}
                  if vis_pos.is_a?(Hash) && vis_pos['x'] && vis_pos['y']
                    selector = "coordinates(#{vis_pos['x']},#{vis_pos['y']})"
                  else
                    selector = tag
                  end
                end
                
                element_id = nil
                counter = 0
                loop do
                  candidate_id = "visual_#{idx}_#{counter}"
                  unless existing_element_ids.include?(candidate_id)
                    element_id = candidate_id
                    existing_element_ids.add(candidate_id)
                    break
                  end
                  counter += 1
                end
                
                detection_note = if detection_method == 'ocr'
                  '[OCR Detected]'
                elsif detection_method == 'vision_api'
                  '[Visual Detection]'
                else
                  '[Visual Detection]'
                end
                
                element_string = "#{element_id} | #{tag} | #{selector} | \"#{text}\" | #{detection_note}"
                new_element_strings << element_string
              end
              
              new_elements_to_add = new_element_strings.reject do |vis_el_str|
                vis_text = vis_el_str.split(' | ').find { |p| p.start_with?('"') }&.gsub('"', '') || ''
                dom_elements.any? do |dom_el_str|
                  dom_text = dom_el_str.split(' | ').find { |p| p.start_with?('"') }&.gsub('"', '') || ''
                  vis_text.length > 2 && dom_text.downcase.include?(vis_text.downcase)
                end
              end
              
              if new_elements_to_add.any?
                dom_elements.concat(new_elements_to_add)
                @element_map = parse_dom_elements(dom_elements)
                
                visual_summary = detected_texts.first(5).join("', '")
                log("✓ Auto visual scan found #{new_elements_to_add.length} elements: '#{visual_summary}'", type: :success)
                @history << "AUTO: Visual scan found #{new_elements_to_add.length} elements: '#{visual_summary}'. These are now available."
                @orchestrator_state.record_action(action: { tool: "read_screen_auto" }, result: {}, url_before: current_url, url_after: current_url)
              else
                log("⚠️ Auto visual scan found no new elements", type: :warning)
                @history << "AUTO: Visual scan found no new elements. DOM may be accurate."
                @orchestrator_state.record_action(action: { tool: "read_screen_auto" }, result: {}, url_before: current_url, url_after: current_url)
              end
            else
              log("⚠️ Auto visual scan found no elements", type: :warning)
              @history << "AUTO: Visual scan found no elements."
              @action_history << "read_screen_auto"
            end
          rescue => e
            log("⚠️ Auto visual detection failed: #{e.message}", type: :warning)
            @history << "AUTO: Visual detection failed: #{e.message}"
            @action_history << "read_screen_auto"
          end
        end
        
        # Use orchestrator state to find unused elements
        action_sequences = @orchestrator_state.instance_variable_get(:@loop_prevention)[:action_sequences]
        used_element_ids = action_sequences.map { |s| s[:element_id] }.compact.to_set
        unused_elements = @element_map.keys.reject { |elem_id| 
          used_element_ids.include?(elem_id)
        }.first(10)
        
        if unused_elements.any?
          unused_with_info = unused_elements.map do |elem_id|
            element_string = dom_elements.find { |e| e.start_with?(elem_id) }
            if element_string
              parts = element_string.split(' | ')
              text = parts.find { |p| p.start_with?('"') && p.end_with?('"') }&.gsub('"', '')
              tag = parts[1]
              "#{elem_id} (#{tag}#{text ? ": \"#{text}\"" : ''})"
            else
              elem_id
            end
          end
          
          feedback_msg = "CRITICAL: You're stuck. Try a DIFFERENT element ID from this list: #{unused_with_info.join(', ')}. Pick one that helps your goal."
          @history << feedback_msg
          log("💡 #{feedback_msg}", type: :warning)
        end
        
        # Reset action history tracking in orchestrator state
        @orchestrator_state.instance_variable_get(:@loop_prevention)[:action_sequences].clear
        
        if step > 6
          log("⚠️ Still stuck after multiple attempts. Giving up.", type: :error)
          @final_status = { status: AuditStatuses::FAILED, reason: "Unable to make progress - tried multiple approaches without success" }
          break
        end
      end

      strategist = NavigationStrategist.new(
        current_url: current_url,
        history: @url_history,
        persona: @persona,
        dom_elements: dom_elements
      )
      navigation_analysis = strategist.analyze

      if navigation_analysis[:stuck] && step > 2
        log("🔍 Stuck detected - injecting navigation hints...", type: :warning)
        navigation_analysis[:suggestions].each do |suggestion|
          @history << suggestion
          @suggestions << suggestion
          log("💡 #{suggestion}", type: :info)
        end
      end

      if step >= 5 && !navigation_analysis[:stuck]
        prominent_unused = dom_elements.select { |el|
          parts = el.split(" | ")
          element_id = parts[0]
          is_prominent = parts.any? { |p| p == "prominent" }
          action_sequences = @orchestrator_state.instance_variable_get(:@loop_prevention)[:action_sequences]
          used_element_ids = action_sequences.map { |s| s[:element_id] }.compact.to_set
          is_unused = !used_element_ids.include?(element_id)
          
          is_prominent && is_unused
        }
        
        action_sequences = @orchestrator_state.instance_variable_get(:@loop_prevention)[:action_sequences]
        click_count = action_sequences.count { |s| s[:action]&.start_with?("click_") }
        if prominent_unused.any? && click_count >= 3
          element_id = prominent_unused.first.split(" | ")[0]
          hint = "HINT: #{element_id} is a prominent element you haven't tried yet. It might be relevant to your goal."
          @history << hint
          @suggestions << hint
          log("💡 #{hint}", type: :info)
        end
      end

      browser_instance = @browser_service.instance_variable_get(:@browser)
      dom_snapshot = dom_elements.join("\n")
      
      # Always capture screenshot - ensure it's not nil
      begin
        screenshot_base64 = @browser_service.screenshot_base64
        if screenshot_base64.nil? || screenshot_base64.empty?
          log("⚠️ Screenshot capture returned nil/empty, retrying...", type: :warning)
          sleep(0.5)
          screenshot_base64 = @browser_service.screenshot_base64
        end
        if screenshot_base64.nil? || screenshot_base64.empty?
          log("⚠️ Screenshot still nil after retry, using fallback", type: :warning)
          screenshot_base64 = "" # Use empty string instead of nil to ensure it's saved
        end
      rescue => e
        log("⚠️ Screenshot capture failed: #{e.message}", type: :warning)
        screenshot_base64 = "" # Fallback to empty string
      end
      
      # Phase 3: Keep previous screenshot for comparison in ask_brain
      # We'll update @previous_screenshot AFTER the step completes (at the end of the loop)
      current_screenshot_for_diff = screenshot_base64

      filtered_elements = filter_dom_for_persona(dom_elements)
      
      if step == 1 || ENV['DEBUG_ELEMENTS']
        log("📝 Element capture analysis:", type: :info)
        
        # Sort by position-y to analyze
        sorted_by_position = filtered_elements.sort_by do |elem|
          pos_match = elem.match(/position-y="(\d+(?:\.\d+)?)"/)
          pos_match ? pos_match[1].to_f : 99999
        end
        
        # Show TOP elements (header/nav area, y < 200)
        top_elements = sorted_by_position.select do |elem|
          pos_match = elem.match(/position-y="(\d+(?:\.\d+)?)"/)
          pos_match && pos_match[1].to_f < 200
        end
        
        log("   📍 Top of page (y < 200px): #{top_elements.length} elements", type: :info)
        log("   📍 Total elements: #{filtered_elements.length}", type: :info)
        
        if top_elements.any?
          log("   🔝 First 10 top elements:", type: :info)
          top_elements.first(10).each do |e|
            # Format: element_id | tag | selector | text | [hints] | ...
            parts = e.split(' | ')
            summary = parts[0..5].join(' | ')
            log("      #{summary}", type: :info)
          end
        else
          log("   ⚠️ NO elements found in top 200px! Showing first 10 by element_id:", type: :info)
          filtered_elements.first(10).each do |e|
            parts = e.split(' | ')
            summary = parts[0..5].join(' | ')
            log("      #{summary}", type: :info)
          end
        end
        
        # Specifically look for search-related elements
        search_related = filtered_elements.select { |e| 
          e.downcase.include?('search') || e.include?('[search')
        }
        if search_related.any?
          log("   🔍 Found #{search_related.length} search-related element(s):", type: :info)
          search_related.first(3).each do |e|
            parts = e.split(' | ')
            summary = parts[0..6].join(' | ')
            log("      #{summary}", type: :info)
          end
        else
          log("   ⚠️ NO search-related elements found!", type: :warning)
        end
      end
      
      # Build context summary for the agent
      context_notes = []
      orchestrator_context = @orchestrator_state.context
      if orchestrator_context[:discovered_search]
        context_notes << "CONTEXT: Search functionality is available on this site."
      end
      if orchestrator_context[:menu_states] && orchestrator_context[:menu_states].any?
        opened_menus = orchestrator_context[:menu_states].select { |k, v| v == :open }.keys
        context_notes << "CONTEXT: You have opened these menus: #{opened_menus.join(', ')}" if opened_menus.any?
      end
      if orchestrator_context[:navigation_path] && orchestrator_context[:navigation_path].length > 1
        path = orchestrator_context[:navigation_path].last(3).join(' → ')
        context_notes << "CONTEXT: Your navigation path: #{path}"
      end
      
      # Add current goal context with progress information
      # Refresh goal state to ensure we have the latest (goals may have been completed in previous step)
      progress = @orchestrator_state.get_progress
      current_goal = @orchestrator_state.get_next_goal
      
      if current_goal
        current_major = current_goal[:major]
        current_minor = current_goal[:minor]
        completed_majors = progress[:completed_major_count]
        completed_minors = progress[:completed_minor_count]
        total_majors = progress[:total_major_goals]
        total_minors = progress[:total_minor_goals]
        
        goal_progress_context = "🎯 CURRENT GOAL PROGRESS:\n"
        goal_progress_context += "   Overall: #{progress[:overall_percentage]}% complete\n"
        goal_progress_context += "   Major Goals: #{completed_majors}/#{total_majors} completed\n"
        goal_progress_context += "   Minor Goals: #{completed_minors}/#{total_minors} completed\n"
        goal_progress_context += "   Current Major Goal #{current_major[:id]}: #{current_major[:description]}\n"
        goal_progress_context += "   Current Minor Goal #{current_minor[:id]}: #{current_minor[:description]}\n"
        
        # List completed goals
        if completed_majors > 0 || completed_minors > 0
          goal_progress_context += "\n   ✅ COMPLETED GOALS:\n"
          @goal_breakdown[:major_goals].each do |mg|
            if mg[:status] == :completed
              goal_progress_context += "      ✓ Major #{mg[:id]}: #{mg[:description]}\n"
              mg[:minor_goals].each do |mig|
                if mig[:status] == :completed
                  goal_progress_context += "        ✓ Minor #{mig[:id]}: #{mig[:description]}\n"
                end
              end
            end
          end
        end
        
        context_notes << goal_progress_context
      end
      
      # Check for goal text on page - if goal text appears, it's likely completed
      goal_text_found = check_goal_text_on_page(browser_instance)
      if goal_text_found
        log("🎯 Goal text found on page: '#{goal_text_found}' - checking completion...", type: :success)
        step_result = { 
          goal_text_found: true,
          goal_text_match: goal_text_found,
          potential_goal_completion: true
        }
        # Trigger completion verification immediately
        completion_signals = { potential_completion: true, strong_signal: true, reason: "Goal text '#{goal_text_found}' found on page" }
      else
        log("🧠 Analyzing page and planning next action...", type: :info)
        
        # Get next action suggestion from GoalAnalyzer based on current progress
        recent_steps_for_suggestion = @steps.last(5).map do |step|
          {
            tool: step[:tool],
            thought: step[:thought],
            url_before: step[:url_before],
            url_after: step[:url_after],
            feedback: step[:feedback]&.join("; ") || ""
          }
        end
        
        page_content_for_suggestion = begin
          browser_instance.evaluate("document.body.innerText")
        rescue => e
          ""
        end
        
        # Enhance suggestion with current goal context
        current_goal = @orchestrator_state.get_next_goal
        goal_context = if current_goal
          "Current Minor Goal: #{current_goal[:minor][:description]}\nCurrent Major Goal: #{current_goal[:major][:description]}"
        else
          "Working towards overall goal: #{@goal}"
        end
        
        next_action_suggestion = @goal_analyzer.suggest_next_action(
          current_url: current_url,
          page_content: "#{goal_context}\n\n#{page_content_for_suggestion}",
          recent_steps: recent_steps_for_suggestion,
          visible_elements: filtered_elements.first(30),
          screenshot_base64: screenshot_base64
        )
        
        if next_action_suggestion && next_action_suggestion["suggested_action"]
          log("💡 Goal Analyzer Suggestion: #{next_action_suggestion['suggested_action']}", type: :info)
          log("   Reasoning: #{next_action_suggestion['reasoning']}", type: :info) if next_action_suggestion['reasoning']
          log("   Progress: #{next_action_suggestion['progress_assessment']}", type: :info) if next_action_suggestion['progress_assessment']
          
          # Add suggestion to context notes for the brain
          context_notes << "GOAL ANALYZER SUGGESTION: #{next_action_suggestion['suggested_action']}"
          context_notes << "REASONING: #{next_action_suggestion['reasoning']}" if next_action_suggestion['reasoning']
          if next_action_suggestion['alternative_actions']&.any?
            context_notes << "ALTERNATIVE ACTIONS: #{next_action_suggestion['alternative_actions'].join(', ')}"
          end
        end
        
        # Phase 4: Detect visual changes from previous step
        visual_change_info = nil
        if @previous_screenshot && screenshot_base64.present?
          visual_change = detect_visual_change(@previous_screenshot, screenshot_base64)
          if visual_change[:significant_change]
            visual_change_info = "🔄 VISUAL CHANGE DETECTED: Screen changed by ~#{visual_change[:change_percent]}% since previous action. This indicates your previous action had an effect. Analyze what changed to determine next step."
          else
            visual_change_info = "⚠️ NO VISUAL CHANGE: Screen appears unchanged (only #{visual_change[:change_percent]}% different). Your previous action may not have worked. Try a different approach."
          end
        end
        
        # Build comprehensive action history context from @steps and orchestrator state
        # This shows what was attempted, what worked, and what failed
        action_history_context = ""
        if @steps.any?
          recent_steps = @steps.last(8).map.with_index do |step_data, idx|
            step_num = step_data[:step_number] || step_data["step_number"] || (@steps.length - 7 + idx)
            tool = step_data[:tool] || step_data["tool"] || "unknown"
            params = step_data[:parameters] || step_data["parameters"] || {}
            element_id = params.is_a?(Hash) ? (params[:element_id] || params["element_id"]) : nil
            url_before = step_data[:url_before] || step_data["url_before"] || ""
            url_after = step_data[:url_after] || step_data["url_after"] || url_before
            thought = step_data[:thought] || step_data["thought"] || ""
            feedback = step_data[:feedback] || []
            skipped = step_data[:skipped] || false
            error = step_data[:error] || false
            
            # Determine if action was successful
            was_successful = !skipped && !error && 
                           (url_before != url_after || 
                            (feedback.is_a?(Array) && feedback.any? { |f| f.include?("Success") || f.include?("successfully") }))
            
            status_icon = if skipped
              "⏭️ SKIPPED"
            elsif error || (feedback.is_a?(Array) && feedback.any? { |f| f.include?("failed") || f.include?("error") || f.include?("not found") })
              "❌ FAILED"
            elsif was_successful
              "✅ SUCCESS"
            else
              "🔄 ATTEMPTED"
            end
            
            action_desc = "#{status_icon} Step #{step_num}: #{tool}"
            action_desc += " on element_id=#{element_id}" if element_id
            if url_before != url_after
              action_desc += " (navigated: #{url_before} → #{url_after})"
            end
            if thought.present?
              thought_short = thought.length > 50 ? thought[0..47] + "..." : thought
              action_desc += "\n   Thought: #{thought_short}"
            end
            if feedback.is_a?(Array) && feedback.any?
              feedback_short = feedback.join("; ").length > 80 ? feedback.join("; ")[0..77] + "..." : feedback.join("; ")
              action_desc += "\n   Result: #{feedback_short}"
            end
            action_desc
          end.join("\n\n")
          
          # Get comprehensive forbidden list from orchestrator state
          failed_elements = @orchestrator_state.context[:failed_element_ids] || Set.new
          element_interactions = @orchestrator_state.instance_variable_get(:@loop_prevention)[:element_interactions] || {}
          overused_elements = element_interactions.select { |_, count| count >= OrchestratorState::MAX_ELEMENT_INTERACTIONS }.keys
          
          forbidden_list = []
          forbidden_list << "Failed elements: #{failed_elements.to_a.join(', ')}" if failed_elements.any?
          forbidden_list << "Overused elements (#{OrchestratorState::MAX_ELEMENT_INTERACTIONS}+ attempts): #{overused_elements.join(', ')}" if overused_elements.any?
          forbidden_section_text = forbidden_list.any? ? "\n   🚫 DO NOT RETRY: #{forbidden_list.join('; ')}" : ""
          
          # Get recent action patterns to detect loops
          action_sequences = @orchestrator_state.instance_variable_get(:@loop_prevention)[:action_sequences] || []
          recent_actions = action_sequences.last(5).map { |s| "#{s[:action]} on #{s[:element_id] || 'unknown'}" }.join(", ")
          
          action_history_context = "\n📋 RECENT ACTIONS TAKEN (Currently on Step #{step + 1} of #{MAX_STEPS}):\n#{recent_steps}#{forbidden_section_text}\n\n⚠️ LOOP PREVENTION RULES:\n- Review what you've already tried above - pay attention to ❌ FAILED and ⏭️ SKIPPED actions\n- Do NOT repeat the same action/target combination that failed\n- Do NOT retry failed or overused elements listed above\n- If your previous action didn't produce the expected result, try a DIFFERENT element, approach, or strategy\n- Check the visual change feedback below to see if your actions are having an effect\n- Recent action pattern: #{recent_actions}\n"
        end
        
        # Capture the MOST RECENT screenshot right before asking the brain
        # This ensures we're making decisions based on the absolute latest state
        most_recent_screenshot = begin
          fresh_screenshot = @browser_service.screenshot_base64
          if fresh_screenshot.present? && !fresh_screenshot.empty?
            log("📸 Captured fresh screenshot for decision-making (Step #{step + 1})", type: :info)
            fresh_screenshot
          else
            log("⚠️ Fresh screenshot capture failed, using previous screenshot", type: :warning)
            screenshot_base64
          end
        rescue => e
          log("⚠️ Error capturing fresh screenshot: #{e.message}, using previous", type: :warning)
          screenshot_base64
        end
        
        # Phase 4: Pass previous step_result and screenshot for visual context
        # Use the most recent screenshot to ensure decisions are based on current state
        action = ask_brain(
          filtered_elements, 
          current_url, 
          navigation_analysis, 
          context_notes, 
          step_result: @previous_step_result,
          previous_screenshot: @previous_screenshot,
          current_screenshot: most_recent_screenshot,
          visual_change_info: visual_change_info,
          action_history_context: action_history_context,
          step_number: step + 1,
          current_goal: current_goal,
          progress: progress
        )
        
        # Check if action should be skipped due to loop prevention BEFORE executing
        element_id = action.dig("parameters", "element_id")
        
        # Nested actions: If we're in a nested context (modal/dropdown), be more lenient with loop prevention
        # Allow actions within the nested context even if they were tried before
        in_nested_context = @orchestrator_state.context[:nested_action_context] && 
                           @orchestrator_state.context[:nested_action_depth] > 0
        
        should_skip = if in_nested_context
          # In nested context, only skip if it's the exact same action on exact same element multiple times
          # Allow different actions within the nested context
          recent_actions = @orchestrator_state.instance_variable_get(:@loop_prevention)[:action_sequences].last(3)
          exact_repeat = recent_actions.any? { |a| 
            a[:action] == "#{action['tool']}_#{element_id}" && 
            a[:element_id] == element_id 
          }
          exact_repeat && recent_actions.count { |a| a[:action] == "#{action['tool']}_#{element_id}" } >= 2
        else
          @orchestrator_state.should_skip_action?(
            action: action,
            element_id: element_id,
            url: current_url
          )
        end
        
        if should_skip
          log("⚠️ Skipping action due to loop prevention: #{action['tool']} on #{element_id}", type: :warning)
          
          # Still record the skipped action to track that we tried it
          @orchestrator_state.record_action(
            action: action,
            result: { skipped: true, reason: "loop_prevention" },
            url_before: current_url,
            url_after: current_url,
            element_id: element_id,
            dom_hash: @previous_dom_hash
          )
          
          step_result = {
            thought: "Skipped action to prevent loop - #{action['thought']}",
            tool: action["tool"],
            url_before: current_url,
            url_after: current_url,
            feedback: ["Action skipped to prevent loop - element #{element_id} has been tried too many times or failed previously"],
            step_number: step + 1,
            skipped: true
          }
        else
          step_result = execute_action(action, dom_snapshot: dom_snapshot, screenshot_base64: screenshot_base64, initial_dom_count: dom_elements.length, dom_elements: dom_elements)
          
          # Record action in orchestrator state IMMEDIATELY after execution
          # This ensures the next step knows what was just attempted
          url_after = @browser_service.current_url
          @orchestrator_state.record_action(
            action: action,
            result: step_result,
            url_before: current_url,
            url_after: url_after,
            element_id: element_id,
            dom_hash: @previous_dom_hash
          )
          
          # Mark element as failed if action failed
          # BUT: Don't mark form fields as failed if we're typing - allow retrying different fields
          if step_result.is_a?(Hash) && (step_result[:error] || (step_result[:feedback] && step_result[:feedback].any? { |f| f.include?("failed") || f.include?("error") || f.include?("not found") }))
            tool = action["tool"] || action[:tool]
            # Only mark as failed if it's not a typing action on a form field
            # Typing might fail on one field but work on another
            unless tool == "type" && element_id && element_id.match?(/element_\d+|input|field/)
              @orchestrator_state.mark_element_failed(element_id) if element_id
              log("❌ Action failed, marking element #{element_id} as failed", type: :warning)
            end
          elsif step_result.is_a?(Hash) && action["tool"] == "type" && element_id
            # Track successfully typed fields to allow filling multiple fields
            @orchestrator_state.context[:successfully_typed_fields] << element_id
          end
          
          # Check if nested action should be completed (e.g., option selected, modal form submitted)
          # If nested action is complete, exit nested context
          if step_result.is_a?(Hash) && in_nested_context
            # Increment nested context step counter
            @orchestrator_state.increment_nested_context_steps
            
            # Check timeout first
            if @orchestrator_state.nested_context_timed_out?
              log("⏱️ Nested context timeout - exiting after #{@orchestrator_state.context[:nested_context_steps]} steps", type: :warning)
              nested_complete = true
            # Check if visual detection flagged exit
            elsif @orchestrator_state.context[:nested_context_should_exit]
              log("👁️ Exiting nested context - elements no longer visible (visual detection)", type: :info)
              nested_complete = true
              @orchestrator_state.context[:nested_context_should_exit] = false
            else
              nested_complete = case action["tool"]
              when "select"
                # Selecting from dropdown completes the nested action
                true
              when "click"
                # Clicking an option/button in nested context might complete it
                # Check if URL changed or if we're back to base state
                url_changed = step_result[:url_after] && step_result[:url_before] != step_result[:url_after]
                feedback_complete = step_result[:feedback]&.any? { |f| 
                  f.downcase.include?("submitted") || 
                  f.downcase.include?("closed") || 
                  f.downcase.include?("dismissed") || 
                  f.downcase.include?("canceled") ||
                  f.downcase.include?("back") ||
                  f.downcase.include?("completed")
                }
                url_changed || feedback_complete
              when "type"
                # Typing in nested form - continue nested context
                false
              else
                false
              end
              
              # Check if revealed elements from nested context are no longer in DOM
              # This indicates the modal/dropdown was closed
              if !nested_complete && nested_context = @orchestrator_state.context[:nested_action_context]
                revealed_elements = nested_context[:revealed_elements] || []
                if revealed_elements.any?
                  # Check if any of the revealed elements are still in the current DOM
                  current_element_ids = dom_elements.map { |e| e.split(' | ').first }.to_set
                  revealed_still_present = revealed_elements.any? { |el_id| current_element_ids.include?(el_id) }
                  
                  if !revealed_still_present
                    log("🔍 Revealed elements no longer in DOM - nested context likely closed", type: :info)
                    nested_complete = true
                  end
                end
              end
            end
            
            if nested_complete
              @orchestrator_state.context[:nested_action_depth] = [@orchestrator_state.context[:nested_action_depth] - 1, 0].max
              if @orchestrator_state.context[:nested_action_depth] == 0
                @orchestrator_state.context[:nested_action_context] = nil
                @orchestrator_state.context[:nested_action_stack].pop
                @orchestrator_state.reset_nested_context_tracking
                log("✅ Exited nested action context - nested workflow completed", type: :success)
              else
                @orchestrator_state.context[:nested_action_stack].pop
                log("🔄 Nested action completed, remaining depth: #{@orchestrator_state.context[:nested_action_depth]}", type: :info)
              end
            end
          end
          
          # Store action in history for loop prevention context (legacy support)
          @action_history << {
            tool: action["tool"],
            element_id: element_id,
            url: url_after,
            step_number: step + 1,
            thought: action["thought"],
            success: !step_result.is_a?(Hash) || !step_result[:error]
          }
          
          # Keep only last 10 actions to prevent memory bloat
          @action_history = @action_history.last(10)
        end
        
        completion_signals = detect_completion_signals(step_result, action)
      end
      
      # Check for captcha or bot detection
      captcha_detected = check_captcha_or_bot_detection(browser_instance)
      if captcha_detected
        log("🛑 CAPTCHA or bot detection detected: #{captcha_detected[:message]}", type: :error)
        log("⚠️ Please disable bot detection on your website to run audits", type: :warning)
        @final_status = { 
          status: AuditStatuses::FAILED, 
          reason: "CAPTCHA or bot detection detected: #{captcha_detected[:message]}. Please disable bot detection on your website to run audits.",
          captcha_detected: true
        }
        @audit&.update(status: AuditStatuses::FAILED, final_result: @final_status)
        broadcast_status("Failed: CAPTCHA detected")
        raise "CAPTCHA detected - audit stopped"
      end
      
      completion_signals ||= detect_completion_signals(step_result, action) if step_result.is_a?(Hash)
      
      # If goal text was found, create a proper step result
      if step_result.is_a?(Hash) && step_result[:goal_text_found]
        step_result[:thought] = "Found goal text on page: '#{step_result[:goal_text_match]}'"
        step_result[:tool] = "goal_detected"
        step_result[:url_before] = current_url
        step_result[:url_after] = current_url
        step_result[:feedback] = ["Goal text found on page - task may be complete"]
      end
      
      # Add step number to step_result for history tracking
      step_result[:step_number] = step + 1
      @steps << step_result
      
      # ALWAYS use AI screenshot analysis when there's potential completion
      has_screenshot = screenshot_base64.present? && !screenshot_base64.empty?
      
      if completion_signals[:potential_completion] && has_screenshot
        puts "\n" + "─" * 80
        log("🔍 POTENTIAL COMPLETION DETECTED: Using AI to analyze screenshot and verify goal completion...", type: :info)
        log("📋 Original Goal: #{@goal}", type: :info)
        puts "─" * 80
        
        browser_instance = @browser_service.instance_variable_get(:@browser)
        page_content = browser_instance.evaluate("document.body.innerText")
        
        recent_steps_for_verification = @steps.last(5).map do |step|
          {
            thought: step[:thought],
            tool: step[:tool],
            url_before: step[:url_before],
            url_after: step[:url_after],
            feedback: step[:feedback]&.join("; ") || ""
          }
        end
        
        # Get current screenshot for visual verification
        current_screenshot = screenshot_base64 || @browser_service.screenshot_base64 rescue nil
        
        # Always use CompletionValidator with screenshot when potential completion is detected
        validator = CompletionValidator.new(
          goal: @goal,
          current_url: current_url,
          page_content: page_content,
          recent_steps: recent_steps_for_verification,
          strictness: @persona.verification_strictness,
          screenshot_base64: current_screenshot
        )
        
        validation_result = validator.validate
        
        if CompletionStatuses.completed?(validation_result[:status])
          log("🎉 Task verified as COMPLETED via AI screenshot analysis: #{validation_result[:reason]}", type: :success)
          log("📸 Evidence: #{validation_result[:evidence]}", type: :info) if validation_result[:evidence]
          log("🎯 Confidence: #{validation_result[:confidence]}%", type: :info) if validation_result[:confidence]
          @final_status = { 
            status: validation_result[:status], 
            reason: validation_result[:reason],
            validation_status: validation_result[:status],
            confidence: validation_result[:confidence],
            evidence: validation_result[:evidence]
          }
          save_completion_step(current_url: current_url, screenshot_base64: screenshot_base64, reason: validation_result[:reason], step_number: step + 1)
          break
        else
          log("❌ AI analysis indicates goal NOT completed: #{validation_result[:reason]}", type: :warning)
          log("📝 Missing evidence: #{validation_result[:missing_evidence]}", type: :info) if validation_result[:missing_evidence]
          log("🔄 Continuing to work towards goal...", type: :info)
          # Continue to next iteration - don't run other verification checks
          next
        end
      end
      
      # Always capture the MOST RECENT screenshot after action to show the result
      # This ensures the saved step has the latest state
      begin
        post_action_screenshot = @browser_service.screenshot_base64
        if post_action_screenshot.present? && !post_action_screenshot.empty?
          screenshot_base64 = post_action_screenshot
          log("📸 Screenshot captured after action (Step #{step + 1})", type: :info)
        elsif screenshot_base64.nil? || screenshot_base64.empty?
          log("⚠️ Post-action screenshot capture failed, using pre-action screenshot", type: :warning)
        end
      rescue => e
        log("⚠️ Post-action screenshot capture error: #{e.message}", type: :warning)
        # Keep the pre-action screenshot if post-action capture fails
      end
      
      # Update orchestrator state with the action result to track progress
      # This ensures the next step knows what's been completed
      if step_result.is_a?(Hash)
        url_after_action = step_result[:url_after] || @browser_service.current_url
        @orchestrator_state.record_action(
          action: action,
          result: step_result,
          url_before: step_result[:url_before] || current_url,
          url_after: url_after_action,
          element_id: action.dig("parameters", "element_id"),
          dom_hash: @previous_dom_hash
        )
      end
      
      save_step(step_result, step + 1, dom_snapshot: dom_snapshot, screenshot_base64: screenshot_base64 || "")
      
      # Store previous step result and screenshot AFTER saving
      # This ensures next step can use them for context
      @previous_step_result = step_result
      @previous_screenshot = screenshot_base64 if screenshot_base64.present?
      
      # Update goal progress and refresh current goal state after step
      # This ensures the next iteration knows the updated goal state
      progress = @orchestrator_state.get_progress
      
      # Check if we should advance to next goal based on step result
      # This happens here so the next step knows the updated goal
      if step_result.is_a?(Hash) && !step_result[:skipped] && !step_result[:error]
        # Check if current minor goal might be complete
        current_minor = @orchestrator_state.get_current_minor_goal
        if current_minor && (step_result[:url_after] != step_result[:url_before] || step_result[:feedback]&.any? { |f| f.include?("success") || f.include?("completed") })
          # Minor goal might be progressing - will be checked in check_goal_completion
        end
      end
      
      # Refresh goal state for next iteration
      @orchestrator_state.get_progress
      
      if step_result[:revealed_new_elements] && step_result[:new_element_texts]
        new_options = step_result[:new_element_texts].join(", ")
        @history << "IMPORTANT: New menu appeared! These new element IDs are now available: #{new_options}. Click one of THESE element IDs in your next action."
        log("💡 Agent should now see and explore: #{new_options}", type: :info)
        
        # Enter nested action context - we're now in a modal/dropdown/menu
        nested_context = {
          trigger_action: action["tool"],
          trigger_element: element_id,
          revealed_elements: step_result[:new_element_texts],
          started_at: Time.current
        }
        @orchestrator_state.context[:nested_action_context] = nested_context
        @orchestrator_state.context[:nested_action_depth] += 1
        @orchestrator_state.context[:nested_action_stack] << nested_context
        @orchestrator_state.context[:nested_context_started_at] = Time.current
        @orchestrator_state.context[:nested_context_steps] = 0
        @orchestrator_state.context[:nested_context_dom_snapshot] = @previous_dom_hash
        log("🔄 Entered nested action context (depth: #{@orchestrator_state.context[:nested_action_depth]})", type: :info)
      end

      # Check for goal text on page - if goal text appears, it's likely completed
      if step_result.is_a?(Hash) && step_result[:goal_text_found]
        completion_signals = { potential_completion: true, strong_signal: true, reason: "Goal text found on page" }
      else
        completion_signals = detect_completion_signals(step_result, action)
      end
      
      # Always use screenshot-based validation when screenshots are available
      # This enables visual verification for all goals (dark mode, UI changes, etc.)
      has_screenshot = screenshot_base64.present? && !screenshot_base64.empty?
      
      # Check if this is a visual goal
      is_visual_goal = (
        @goal.downcase.include?('dark mode') ||
        @goal.downcase.include?('theme') ||
        @goal.downcase.include?('toggle') ||
        @goal.downcase.include?('switch') ||
        @goal.downcase.include?('change') ||
        @goal.downcase.include?('visual') ||
        @goal.downcase.include?('appearance') ||
        @goal.downcase.include?('color') ||
        @goal.downcase.include?('mode')
      )
      
      # Use screenshot validation for:
      # 1. Visual tasks (checkboxes, forms, dark mode, UI changes)
      # 2. Any task with strong completion signals
      # 3. Any task where we have a screenshot available AND potential completion
      # 4. ALWAYS for visual goals when screenshot is available
      should_use_screenshot_validation = (
        @goal.downcase.include?('checkbox') ||
        @goal.downcase.include?('check all') ||
        @goal.downcase.include?('form') ||
        is_visual_goal ||
        step_result[:all_checkboxes_checked] ||
        (completion_signals[:potential_completion] && completion_signals[:strong_signal]) ||
        (has_screenshot && completion_signals[:potential_completion] && is_visual_goal) ||
        (has_screenshot && completion_signals[:potential_completion] && @goal.downcase.include?('submit'))
      )
      
      if step_result[:needs_verification] || 
         (completion_signals[:potential_completion] && @task_context.action_type == "add_to_cart") ||
         should_use_screenshot_validation
        puts "\n" + "─" * 80
        log("🔍 VERIFICATION: Checking if correct item was added...", type: :info)
        puts "─" * 80
        browser_instance = @browser_service.instance_variable_get(:@browser)
        page_content = browser_instance.evaluate("document.body.innerText")
        
        recent_steps_for_verification = @steps.last(5).map do |step|
          {
            thought: step[:thought],
            tool: step[:tool],
            url_before: step[:url_before],
            url_after: step[:url_after],
            feedback: step[:feedback]&.join("; ") || ""
          }
        end
        
        # Get current screenshot for visual verification
        current_screenshot = screenshot_base64 || @browser_service.screenshot_base64 rescue nil
        
        # Use CompletionValidator with screenshot for visual tasks, otherwise use strategy
        if should_use_screenshot_validation
          validator = CompletionValidator.new(
            goal: @goal,
            current_url: current_url,
            page_content: page_content,
            recent_steps: recent_steps_for_verification,
            strictness: @persona.verification_strictness,
            screenshot_base64: current_screenshot,
            goal_analysis: @goal_analysis
          )
          
          validation_result = validator.validate
          
          if CompletionStatuses.completed?(validation_result[:status])
            log("🎉 Task verified as completed via visual analysis: #{validation_result[:reason]}", type: :success)
            log("📸 Evidence: #{validation_result[:evidence]}", type: :info) if validation_result[:evidence]
            log("🎯 Confidence: #{validation_result[:confidence]}%", type: :info) if validation_result[:confidence]
            @final_status = { 
              status: validation_result[:status], 
              reason: validation_result[:reason],
              validation_status: validation_result[:status],
              confidence: validation_result[:confidence],
              evidence: validation_result[:evidence]
            }
            save_completion_step(current_url: current_url, screenshot_base64: current_screenshot, reason: validation_result[:reason], step_number: step + 1)
            break
          else
            log("❌ Verification failed: #{validation_result[:reason]}", type: :error)
            log("📝 Missing evidence: #{validation_result[:missing_evidence]}", type: :info) if validation_result[:missing_evidence]
            # Don't break - continue trying
          end
        else
          verification_result = @task_context.verification_strategy.verify(
            current_url: current_url,
            page_content: page_content,
            recent_steps: recent_steps_for_verification
          )
          
          if verification_result[:completed]
            verification_status = verification_result[:status] || "completed"
            log("🎉 Task verified as completed: #{verification_result[:reason]}", type: :success)
            @final_status = { status: verification_status, reason: verification_result[:reason] }
            save_completion_step(current_url: current_url, screenshot_base64: screenshot_base64, reason: verification_result[:reason], step_number: step + 1)
            break
          else
            log("❌ Verification failed: #{verification_result[:reason]}", type: :error)
          end
        end
      elsif completion_signals[:strong_signal]
        # For strong signals, ALWAYS verify with AI screenshot analysis if available
        if screenshot_base64.present? && !screenshot_base64.empty?
          log("🔍 Strong completion signal detected - using AI to analyze screenshot...", type: :info)
          browser_instance = @browser_service.instance_variable_get(:@browser)
          page_content = browser_instance.evaluate("document.body.innerText")
          
          recent_steps_for_verification = @steps.last(5).map do |step|
            {
              thought: step[:thought],
              tool: step[:tool],
              url_before: step[:url_before],
              url_after: step[:url_after],
              feedback: step[:feedback]&.join("; ") || ""
            }
          end
          
          validator = CompletionValidator.new(
            goal: @goal,
            current_url: current_url,
            page_content: page_content,
            recent_steps: recent_steps_for_verification,
            strictness: @persona.verification_strictness,
            screenshot_base64: screenshot_base64
          )
          
          validation_result = validator.validate
          
          if CompletionStatuses.completed?(validation_result[:status])
            log("🎉 Task verified as COMPLETED via AI screenshot analysis: #{validation_result[:reason]}", type: :success)
            log("📸 Evidence: #{validation_result[:evidence]}", type: :info) if validation_result[:evidence]
            log("🎯 Confidence: #{validation_result[:confidence]}%", type: :info) if validation_result[:confidence]
            @final_status = { 
              status: validation_result[:status], 
              reason: validation_result[:reason],
              validation_status: validation_result[:status],
              confidence: validation_result[:confidence],
              evidence: validation_result[:evidence]
            }
            save_completion_step(current_url: current_url, screenshot_base64: current_screenshot, reason: validation_result[:reason], step_number: step + 1)
            break
          else
            log("❌ AI analysis indicates goal NOT completed: #{validation_result[:reason]}", type: :warning)
            log("📝 Missing evidence: #{validation_result[:missing_evidence]}", type: :info) if validation_result[:missing_evidence]
            log("🔄 Continuing to work towards goal...", type: :info)
          end
        else
          puts "\n" + "─" * 80
          log("🎉 Task completed (unverified - no screenshot available): #{completion_signals[:reason]}", type: :success)
          puts "─" * 80
          @final_status = { status: CompletionStatuses::COMPLETED, reason: completion_signals[:reason] || "Task completed based on completion signals" }
          save_completion_step(current_url: current_url, screenshot_base64: screenshot_base64, reason: completion_signals[:reason], step_number: step + 1)
          break
        end
      elsif completion_signals[:potential_completion] || action["tool"] == "finish"
        # This should already be handled above, but keep as fallback
        # The main logic above should catch potential_completion with screenshot
        puts "\n" + "─" * 80
        log("🔍 VERIFICATION: Checking task completion...", type: :info)
        puts "─" * 80
        browser_instance = @browser_service.instance_variable_get(:@browser)
        page_content = browser_instance.evaluate("document.body.innerText")
        
        recent_steps_for_verification = @steps.last(5).map do |step|
          {
            thought: step[:thought],
            tool: step[:tool],
            url_before: step[:url_before],
            url_after: step[:url_after],
            feedback: step[:feedback]&.join("; ") || ""
          }
        end
        
        # Always use screenshot-based validation if screenshot is available
        current_screenshot = screenshot_base64 || @browser_service.screenshot_base64 rescue nil
        
        if current_screenshot.present? && !current_screenshot.empty?
          validator = CompletionValidator.new(
            goal: @goal,
            current_url: current_url,
            page_content: page_content,
            recent_steps: recent_steps_for_verification,
            strictness: @persona.verification_strictness,
            screenshot_base64: current_screenshot,
            goal_analysis: @goal_analysis
          )
          
          validation_result = validator.validate
          
          if CompletionStatuses.completed?(validation_result[:status])
            log("🎉 Task verified as COMPLETED via AI screenshot analysis: #{validation_result[:reason]}", type: :success)
            log("📸 Evidence: #{validation_result[:evidence]}", type: :info) if validation_result[:evidence]
            log("🎯 Confidence: #{validation_result[:confidence]}%", type: :info) if validation_result[:confidence]
            @final_status = { 
              status: validation_result[:status], 
              reason: validation_result[:reason],
              validation_status: validation_result[:status],
              confidence: validation_result[:confidence],
              evidence: validation_result[:evidence]
            }
            save_completion_step(current_url: current_url, screenshot_base64: current_screenshot, reason: validation_result[:reason], step_number: step + 1)
            break
          else
            log("❌ AI analysis indicates goal NOT completed: #{validation_result[:reason]}", type: :warning)
            log("📝 Missing evidence: #{validation_result[:missing_evidence]}", type: :info) if validation_result[:missing_evidence]
            # Fall back to strategy-based verification
            verification_result = @task_context.verification_strategy.verify(
              current_url: current_url,
              page_content: page_content,
              recent_steps: recent_steps_for_verification
            )
            
            if verification_result[:completed]
              verification_status = verification_result[:status] || "completed"
              log("🎉 Task verified as completed (strategy fallback): #{verification_result[:reason]}", type: :success)
            @final_status = { status: verification_status, reason: verification_result[:reason] }
            save_completion_step(current_url: current_url, screenshot_base64: current_screenshot, reason: verification_result[:reason], step_number: step + 1)
            break
            else
              log("⚠️ Verification unclear (#{verification_result[:reason]}), continuing...", type: :warning)
            end
          end
        else
          # No screenshot available, use strategy-based verification
          verification_result = @task_context.verification_strategy.verify(
            current_url: current_url,
            page_content: page_content,
            recent_steps: recent_steps_for_verification
          )
          
          if verification_result[:completed]
            verification_status = verification_result[:status] || "completed"
            log("🎉 Task verified as completed: #{verification_result[:reason]}", type: :success)
            @final_status = { status: verification_status, reason: verification_result[:reason] }
            save_completion_step(current_url: current_url, screenshot_base64: screenshot_base64, reason: verification_result[:reason], step_number: step + 1)
            break
          else
            log("⚠️ Verification unclear (#{verification_result[:reason]}), continuing...", type: :warning)
          end
        end
      end

      break if action["tool"] == "give_up"
      
      # CRITICAL: Check completion at minor/major/overall levels AFTER each action
      # This MUST run on every step to catch completion immediately
      current_url_after = @browser_service.current_url
      if check_goal_completion(current_url: current_url_after, screenshot_base64: screenshot_base64)
        log("🎉 GOAL COMPLETION DETECTED! Stopping execution immediately.", type: :success)
        save_completion_step(current_url: current_url_after, screenshot_base64: screenshot_base64, reason: @final_status[:reason], step_number: step + 1)
        
        # Update audit status immediately
        if @audit && @final_status
          @audit.update(status: AuditStatuses::COMPLETED, final_result: @final_status)
          broadcast_status("Completed")
        end
        
        # CRITICAL: Break immediately - do not continue
        break
      end
      
      # Double-check: If final_status is set to completed, stop immediately
      if @final_status && CompletionStatuses.completed?(@final_status[:status])
        log("✅ Completion confirmed. Stopping execution.", type: :success)
        break
      end
      
      # Refresh goal state after step completion check
      # This ensures the next iteration knows the updated goal progress and current goal
      progress = @orchestrator_state.get_progress
      current_goal = @orchestrator_state.get_next_goal
      
      # Log updated goal state for next iteration
      if current_goal
        log("🔄 Goal state updated for next step: Working on Minor #{current_goal[:minor][:id]} - #{current_goal[:minor][:description]}", type: :info)
      end

      sleep(1.5)
      new_url = @browser_service.current_url
      if new_url != current_url
        @previous_url = current_url
        log("📍 Navigation detected", type: :info)
        log("   From: #{current_url}")
        log("   To:   #{new_url}")
        @orchestrator_state.context[:navigation_path] << new_url
      end
    end

    puts "\n" + "═" * 80
    
    # CRITICAL: Final check for completion before ending
    # This catches cases where completion was detected but loop continued
    if !@final_status || !CompletionStatuses.completed?(@final_status[:status])
      # Do a final completion check
      final_url = @browser_service.current_url rescue @url
      final_screenshot = @browser_service.screenshot_base64 rescue nil
      if check_goal_completion(current_url: final_url, screenshot_base64: final_screenshot)
        log("🎉 Final completion check detected goal completion!", type: :success)
      end
    end
    
    @final_status ||= { status: AuditStatuses::FAILED, reason: "Reached max steps" }
    status_emoji = CompletionStatuses.completed?(@final_status[:status]) ? "✅" : "❌"
    log("#{status_emoji} FINAL STATUS: #{@final_status[:status].upcase}", type: CompletionStatuses.completed?(@final_status[:status]) ? :success : :error)
    log("   Reason: #{@final_status[:reason]}")
    puts "═" * 80
    
    # CRITICAL: Ensure audit status is updated to match final_status
    if @audit && @final_status
      final_status_value = case @final_status[:status]
      when CompletionStatuses::COMPLETED, CompletionStatuses::LIKELY_COMPLETED
        AuditStatuses::COMPLETED
      when AuditStatuses::CANCELLED
        AuditStatuses::CANCELLED
      else
        AuditStatuses::FAILED
      end
      @audit.update(status: final_status_value, final_result: @final_status)
      broadcast_status(final_status_value == AuditStatuses::COMPLETED ? "Completed" : "Failed")
    end
    
    # Save completion step if status is completed and we haven't saved one yet
    if CompletionStatuses.completed?(@final_status[:status]) && @audit
      final_url = @browser_service.current_url rescue nil
      last_step = @audit.audit_steps.order(:step_number).last
      # Only save if the last step wasn't already a completion step
      if last_step.nil? || last_step.tool_used != "completion"
        begin
          final_screenshot = @browser_service.screenshot_base64 rescue nil
          save_completion_step(
            current_url: final_url || @url,
            screenshot_base64: final_screenshot,
            reason: @final_status[:reason],
            step_number: (last_step&.step_number || @steps.length) + 1
          )
        rescue => e
          log("⚠️ Failed to save final completion step: #{e.message}", type: :warning)
        end
      end
    end
    
    final_status_value = case @final_status[:status]
    when CompletionStatuses::COMPLETED, CompletionStatuses::LIKELY_COMPLETED
      AuditStatuses::COMPLETED
    else
      AuditStatuses::FAILED
    end
    
    # Finalize audit status FIRST - audit must be complete before UX feedback
    @audit&.update(
      status: final_status_value,
      final_result: @final_status
    )
    broadcast_status(final_status_value.capitalize)
    
    log("✅ Audit completed with status: #{final_status_value}", type: :success)
    
    # UX feedback ONLY runs after audit is fully complete
    # It uses the complete audit results including all saved steps from database
    begin
      log("🎨 Starting UX feedback generation (post-completion analysis)...", type: :info)
      
      # Reload audit to get all saved steps from database
      @audit.reload if @audit
      
      # Get all steps from database to ensure complete data
      db_steps = @audit ? @audit.audit_steps.order(:step_number).to_a : []
      log("📊 Analyzing #{db_steps.length} saved steps and final status: #{@final_status[:status]}", type: :info)
      
      ux_feedback = generate_ux_feedback_from_completed_audit
      
      if ux_feedback && !ux_feedback["error"]
        log("📝 UX feedback received, saving to audit...", type: :info)
        update_audit_with_ux_feedback(ux_feedback)
        log("✨ UX feedback complete and displayed in UI", type: :success)
      elsif ux_feedback && ux_feedback["error"]
        log("⚠️ UX feedback generation error: #{ux_feedback['error']}", type: :warning)
        update_audit_with_ux_feedback(ux_feedback)
      else
        log("⚠️ UX feedback generation returned nil", type: :warning)
      end
    rescue => e
      log("❌ Error during UX feedback generation: #{e.class} - #{e.message}", type: :error)
      log("   #{e.backtrace.first(5).join("\n   ")}", type: :error)
      
      error_feedback = {
        "error" => "#{e.class}: #{e.message}",
        "generated_at" => Time.current.iso8601
      }
      update_audit_with_ux_feedback(error_feedback)
    end
    
    build_results
  ensure
    # CRITICAL: Always close browser, even if cancelled or on error
    # This ensures browser resources are freed for future audits
    begin
      if @browser_service
        log("🧹 Cleaning up browser service...", type: :info)
        @browser_service.quit
        log("✅ Browser service closed successfully", type: :info)
      end
    rescue => e
      log("⚠️ Error closing browser service: #{e.message}", type: :warning)
      puts "⚠️ Browser cleanup error: #{e.message}"
      puts e.backtrace.first(3).join("\n")
      # Try to force close if normal quit fails
      begin
        if @browser_service && @browser_service.instance_variable_get(:@browser)
          browser = @browser_service.instance_variable_get(:@browser)
          browser.quit if browser.respond_to?(:quit)
        end
      rescue => force_error
        log("⚠️ Force close also failed: #{force_error.message}", type: :warning)
      end
    end
  end

  def save_completion_step(current_url:, screenshot_base64: nil, reason: nil, step_number: nil)
    return unless @audit
    
    # Capture final screenshot if not provided
    final_screenshot = screenshot_base64
    if final_screenshot.nil? || final_screenshot.empty?
      begin
        final_screenshot = @browser_service.screenshot_base64
      rescue => e
        log("⚠️ Failed to capture completion screenshot: #{e.message}", type: :warning)
      end
    end
    
    completion_thought = if @final_status && CompletionStatuses.completed?(@final_status[:status])
      "✅ Goal completed: #{@final_status[:reason]}"
    elsif reason
      "✅ #{reason}"
    else
      "✅ Task completed successfully"
    end
    
    completion_feedback = []
    if @final_status
      completion_feedback << "Status: #{@final_status[:status]}"
      completion_feedback << "Reason: #{@final_status[:reason]}"
      completion_feedback << "Confidence: #{@final_status[:confidence]}%" if @final_status[:confidence]
      completion_feedback << "Evidence: #{@final_status[:evidence]}" if @final_status[:evidence]
    end
    
    progress = @orchestrator_state.get_progress
    completion_feedback << "Progress: #{progress[:overall_percentage]}% complete"
    completion_feedback << "Major Goals: #{progress[:completed_major_count]}/#{progress[:total_major_goals]}"
    completion_feedback << "Minor Goals: #{progress[:completed_minor_count]}/#{progress[:total_minor_goals]}"
    
    next_step_number = step_number || (@steps.length + 1)
    
    completion_step = {
      thought: completion_thought,
      tool: "completion",
      parameters: {},
      url_before: current_url,
      url_after: current_url,
      feedback: completion_feedback
    }
    
    save_step(completion_step, next_step_number, dom_snapshot: nil, screenshot_base64: final_screenshot || "")
    
    log("📸 Completion step saved with screenshot", type: :success)
  end

  def check_goal_completion(current_url:, screenshot_base64: nil)
    # CRITICAL: Always check completion, even if no current minor goal
    # If all goals are complete, we should detect it
    
    # First check: Are all goals already complete?
    progress = @orchestrator_state.get_progress
    if progress[:overall_percentage] >= 100
      log("✅ All goals already marked as complete (100% progress)", type: :success)
      @final_status = {
        status: CompletionStatuses::COMPLETED,
        reason: "All goals have been completed",
        progress: progress
      }
      return true
    end
    
    # Second check: Is there a current minor goal to check?
    current_minor = @orchestrator_state.get_current_minor_goal
    unless current_minor
      # No current goal - check if we should have one or if all are done
      all_majors_complete = @goal_breakdown[:major_goals].all? { |mg| mg[:status] == :completed }
      if all_majors_complete
        log("✅ All major goals complete, no minor goals remaining", type: :success)
        @final_status = {
          status: CompletionStatuses::COMPLETED,
          reason: "All major goals have been completed",
          progress: progress
        }
        return true
      end
      # No current goal but not all complete - might be a state issue, continue
      return false
    end
    
    browser_instance = @browser_service.instance_variable_get(:@browser)
    page_content = begin
      browser_instance.evaluate("document.body.innerText")
    rescue => e
      ""
    end
    
    recent_steps_for_verification = @steps.last(3).map do |step|
      {
        thought: step[:thought],
        tool: step[:tool],
        url_before: step[:url_before],
        url_after: step[:url_after],
        feedback: step[:feedback]&.join("; ") || ""
      }
    end
    
    # Check if current minor goal is complete
    minor_goal_description = current_minor[:description]
    validator = CompletionValidator.new(
      goal: minor_goal_description,
      current_url: current_url,
      page_content: page_content,
      recent_steps: recent_steps_for_verification,
      strictness: @persona.verification_strictness,
      screenshot_base64: screenshot_base64,
      goal_analysis: @goal_analysis
    )
    
    validation_result = validator.validate
    
    if validation_result[:completed] || CompletionStatuses.completed?(validation_result[:status])
      log("✅ Minor goal completed: #{minor_goal_description}", type: :success)
      @orchestrator_state.complete_minor_goal(current_minor[:id])
      
      current_major = @orchestrator_state.get_current_major_goal
      if current_major
        all_minors_complete = current_major[:minor_goals].all? { |mg| mg[:status] == :completed }
        
        if all_minors_complete
          log("🎯 Major goal completed: #{current_major[:description]}", type: :success)
          @orchestrator_state.complete_major_goal(current_major[:id])
          
          # Check if all major goals are complete
          all_majors_complete = @goal_breakdown[:major_goals].all? { |mg| mg[:status] == :completed }
          
          if all_majors_complete
            log("🎉 ALL GOALS COMPLETED!", type: :success)
            final_progress = @orchestrator_state.get_progress
            @final_status = {
              status: CompletionStatuses::COMPLETED,
              reason: "All major and minor goals have been completed",
              progress: final_progress
            }
            
            # CRITICAL: Update audit status immediately when completion is detected
            if @audit
              @audit.update(status: AuditStatuses::COMPLETED, final_result: @final_status)
              broadcast_status("Completed")
            end
            
            return true
          end
        end
      end
    end
    
    false
  end

  private

  def parse_dom_elements(dom_elements)
    map = {}
    dom_elements.each do |element_string|
      parts = element_string.split(" | ")
      next if parts.empty?

      element_id = parts[0]
      tag = parts[1] if parts.length > 1
      original_selector = parts[2] if parts.length > 2
      text_part = parts.find { |p| p.start_with?('"') && p.end_with?('"') }
      href_part = parts.find { |p| p.start_with?("href=") && !p.start_with?("hrefAbsolute=") }
      href_absolute_part = parts.find { |p| p.start_with?("hrefAbsolute=") }
      position_y_part = parts.find { |p| p.start_with?("position-y=") }
      above_fold = parts.any? { |p| p == "above-fold" }

      selector = original_selector
      position_y = position_y_part&.gsub(/^position-y="/, "")&.gsub(/"$/, "")&.to_f || 0

      if href_part && tag == "a"
        href = href_part.gsub(/^href="/, "").gsub(/"$/, "")
        if href
          selectors_to_try = ["a[href=\"#{href}\"]"]
          
          if href_absolute_part
            href_absolute = href_absolute_part.gsub(/^hrefAbsolute="/, "").gsub(/"$/, "")
            selectors_to_try << "a[href=\"#{href_absolute}\"]"
          end
          
          begin
            uri = URI.parse(href)
            if uri.absolute?
              selectors_to_try << "a[href=\"#{uri.path}#{uri.query ? "?#{uri.query}" : ""}\"]"
            else
              selectors_to_try << "a[href=\"/#{href}\"]" unless href.start_with?("/")
              selectors_to_try << "a[href=\"#{href}\"]"
            end
          rescue URI::InvalidURIError
            selectors_to_try << "a[href=\"#{href}\"]"
          end
          
          selectors_to_try << original_selector if original_selector && original_selector != "a"
          selectors_to_try = selectors_to_try.compact.uniq
          
          map[element_id] = {
            selectors: selectors_to_try,
            text: text_part&.gsub(/^"/, "")&.gsub(/"$/, ""),
            tag: tag,
            position_y: position_y,
            above_fold: above_fold
          }
        end
      end
      
      unless map[element_id]
        # Handle coordinate-based selectors from visual detection
        if original_selector&.start_with?("coordinates(")
          # For coordinate selectors, keep them as-is (they'll be handled in click_element)
          selectors = [original_selector]
        else
          selectors = [original_selector].compact.reject { |s| s == "a" || s == tag }
          selectors = [original_selector] if selectors.empty? && original_selector
        end
        
        map[element_id] = {
          selectors: selectors,
          text: text_part&.gsub(/^"/, "")&.gsub(/"$/, ""),
          tag: tag,
          position_y: position_y,
          above_fold: above_fold,
          is_coordinate: original_selector&.start_with?("coordinates(") || false
        }
      end
    end
    map
  end

  def filter_dom_for_persona(dom_elements)
    DomDistiller.format_for_agent(dom_elements, tech_literacy: @persona.tech_literacy)
  end


  def detect_loop?
    return false if @action_history.length < 2
    
    last_two = @action_history.last(2)
    if last_two[0] == last_two[1]
      # Phase 2: Add problematic action to forbidden list
      @forbidden_actions << last_two[0] unless @forbidden_actions.include?(last_two[0])
      return true
    end
    
    return false if @action_history.length < 3
    last_three = @action_history.last(3)
    if last_three.uniq.length == 1
      # Phase 2: Add problematic action to forbidden list
      @forbidden_actions << last_three[0] unless @forbidden_actions.include?(last_three[0])
      return true
    end
    
    return false if @action_history.length < 4
    last_four = @action_history.last(4)
    if last_four.uniq.length <= 2
      # Phase 2: Add most repeated action to forbidden list
      most_common = last_four.group_by(&:itself).max_by { |_, v| v.length }&.first
      @forbidden_actions << most_common unless most_common.nil? || @forbidden_actions.include?(most_common)
      return true
    end
    
    false
  end
  
  def detect_no_progress?
    return false if @url_history.length < 3
    
    last_three_urls = @url_history.last(3).map { |h| h[:url] }
    last_three_urls.uniq.length == 1
  end

  def persona_method_preferences
    methods = @persona.preferred_methods
    preferences = []
    
    if methods.include?(:search) && @persona.should_use_search?
      preferences << "- PREFERRED METHOD: Use search when available. Look for search inputs or use 'trigger_shortcut' with '/' or 'ctrl+k' to open search."
    end
    
    if methods.include?(:navigation) && @persona.should_use_navigation?
      preferences << "- PREFERRED METHOD: Use navigation links and menus when search is not needed. Click through visible navigation elements."
    end
    
    if methods.include?(:shortcuts) && @persona.should_use_shortcuts?
      preferences << "- PREFERRED METHOD: Use keyboard shortcuts (trigger_shortcut tool) for faster navigation. Try '/', 'ctrl+k', or 'escape' for common actions."
    end
    
    if methods.include?(:url_manipulation) && @persona.tech_literacy >= 8
      preferences << "- ADVANCED: You can manipulate URLs directly if needed (high tech literacy)."
    end
    
    preferences.any? ? "\nMETHOD PREFERENCES (based on your persona):\n#{preferences.join("\n")}\n" : ""
  end

  def ask_brain(dom_elements, current_url, navigation_analysis = {}, context_notes = [], step_result: nil, previous_screenshot: nil, current_screenshot: nil, visual_change_info: nil, action_history_context: nil, step_number: nil, current_goal: nil, progress: nil)
    # Phase 3: Update Action Schema to include expected_outcome
    action_schema = <<~SCHEMA
      {
        "thought": "string - your natural thinking process. Break it down: What do you see? What are you looking for? What element matches what you need?",
        "expected_outcome": "string - what you expect to happen after this action (e.g., 'I expect a search bar to appear', 'I expect navigation to a new page')",
        "tool": "click | hover | type | select | read_screen | trigger_shortcut | finish | give_up",
        "parameters": {
          "element_id": "string - the element ID from the DOM list (for click/hover/type/select)",
          "text": "string - text to type (only for type action)",
          "option": "string - option text to select from dropdown (only for select action)",
          "shortcut": "string - keyboard shortcut (for trigger_shortcut: 'ctrl+k', '/', 'escape', 'enter', 'tab')",
          "reason": "string - explanation (for finish/give_up)"
        }
      }
      
      Available tools:
      - "read_screen": Use this when the DOM seems empty, broken, or you cannot find text that should be there. Captures a screenshot and uses OCR.
      - "trigger_shortcut": Send keyboard shortcuts. Common ones: "ctrl+k" or "/" for search, "escape" to close popups, "enter" to submit, "tab" to navigate.
    SCHEMA

    recent_history = @history.last(6)
    has_new_elements_message = recent_history.any? { |h| h.include?("IMPORTANT: New menu appeared") }
    has_search_results_message = recent_history.any? { |h| h.include?("CRITICAL: Search results appeared") || h.include?("ACTION REQUIRED") }
    in_nested_context = @orchestrator_state.context[:nested_action_context] && @orchestrator_state.context[:nested_action_depth] > 0
    
    # Prioritize revealed elements when in nested context
    prioritized_elements = dom_elements.dup
    if in_nested_context && nested_context = @orchestrator_state.context[:nested_action_context]
      revealed_elements = nested_context[:revealed_elements] || []
      if revealed_elements.any?
        # Separate revealed elements from others
        revealed_element_strings = []
        other_element_strings = []
        
        dom_elements.each do |elem_str|
          elem_id = elem_str.split(' | ').first
          if revealed_elements.include?(elem_id)
            revealed_element_strings << "🔄 NESTED: #{elem_str}"
          else
            other_element_strings << elem_str
          end
        end
        
        # Put revealed elements first
        prioritized_elements = revealed_element_strings + other_element_strings
      end
    end
    
    suggestions_section = if navigation_analysis[:recovery_actions]&.any?
      "\nSUGGESTIONS (you may be stuck, consider these):\n#{navigation_analysis[:recovery_actions].map { |a| "- #{a}" }.join("\n")}\n"
    else
      ""
    end
    task_context = if @goal_analysis
      context_parts = []
      
      if @goal_analysis["domain_knowledge"].present?
        context_parts << "CONTEXT: #{@goal_analysis['domain_knowledge']}"
      end

      if @goal_analysis["navigation_strategy"].present? && @goal_analysis["navigation_strategy"] != "explore"
        context_parts << "SUGGESTED APPROACH: #{@goal_analysis['navigation_strategy'].gsub('_', ' ')}"
      end

      if @goal_analysis["key_terms_to_match"]&.any?
        context_parts << "LOOK FOR THESE TERMS: #{@goal_analysis['key_terms_to_match'].join(', ')}"
      end

      if @goal_analysis["likely_element_patterns"]&.any?
        context_parts << "HELPFUL ELEMENTS: #{@goal_analysis['likely_element_patterns'].join(', ')}"
      end
      
      # Note: Next action suggestions are now added dynamically in the run loop based on current progress
      
      context_parts.any? ? "\n#{context_parts.join("\n")}\n" : ""
    else
      ""
    end
    
    context_section = if context_notes.any?
      "\nCONTEXT FROM PREVIOUS STEPS:\n#{context_notes.join("\n")}\n"
    else
      ""
    end
    
    # Phase 2: Inject strategic planning directive
    strategic_directive = @mission_planner.strategic_directive
    strategic_section = strategic_directive.present? ? "\n#{strategic_directive}\n" : ""
    
    # Phase 2: Inject FORBIDDEN_ACTIONS list from orchestrator state
    # Get failed elements and frequently interacted elements from orchestrator state
    failed_elements = @orchestrator_state.context[:failed_element_ids] || Set.new
    action_sequences = @orchestrator_state.instance_variable_get(:@loop_prevention)[:action_sequences]
    element_interactions = @orchestrator_state.instance_variable_get(:@loop_prevention)[:element_interactions]
    
    # Build forbidden list from orchestrator state
    forbidden_items = []
    
    # Add failed elements
    if failed_elements.any?
      forbidden_items << "Failed elements (DO NOT retry): #{failed_elements.to_a.join(', ')}"
    end
    
    # Add elements that have been interacted with too many times
    overused_elements = element_interactions.select { |_, count| count >= OrchestratorState::MAX_ELEMENT_INTERACTIONS }.keys
    if overused_elements.any?
      forbidden_items << "Overused elements (tried #{OrchestratorState::MAX_ELEMENT_INTERACTIONS}+ times): #{overused_elements.join(', ')}"
    end
    
    # Add old forbidden_actions for backward compatibility
    if @forbidden_actions.any?
      forbidden_items.concat(@forbidden_actions.map { |a| "Forbidden action: #{a}" })
    end
    
    forbidden_section = if forbidden_items.any?
      "\n🚫 FORBIDDEN ACTIONS/ELEMENTS:\nYou CANNOT use the following:\n#{forbidden_items.map { |item| "- #{item}" }.join("\n")}\n\n⚠️ CRITICAL: You MUST try a completely different element, approach, or strategy. Do NOT repeat these.\n"
    else
      ""
    end
    
    # Phase 4: Inject Dynamic Context based on state changes
    dynamic_context = ""
    form_fields_context = ""
    
    # Add form field tracking context
    form_fields_context = ""
    filled_form_fields = @orchestrator_state.context[:filled_form_fields] || Set.new
    if filled_form_fields.any?
      filled_list = filled_form_fields.to_a.first(10).join(', ')
      form_fields_context = "\n📋 FILLED FORM FIELDS: The following #{filled_form_fields.length} field(s) have already been filled and should NOT be typed into again: #{filled_list}\n"
      form_fields_context += "CRITICAL: You MUST find and fill the remaining EMPTY fields. Do NOT repeat actions on already-filled fields. Check the form state to see which fields are still empty.\n"
    end
    
    if step_result
      # Warn about captcha errors
      if @captcha_error_detected
        dynamic_context = "\n⚠️ CAPTCHA LIMITATION: A captcha validation error was detected. Form submission cannot be completed automatically due to captcha requirements. This is a known limitation.\n"
      elsif step_result[:form_near_complete]
        form_state = step_result[:form_state]
        if form_state
          completion_percent = form_state['completionPercent'] || 0
          context_msg = "📋 FORM PROGRESS: Form is #{completion_percent}% complete (#{form_state['filledCount']}/#{form_state['totalFields']} fields filled). "
          context_msg += "You should look for a submit button to complete the form."
          dynamic_context = "\n#{context_msg}\n"
        end
      elsif step_result[:form_progress]
        form_state = step_result[:form_state]
        if form_state
          context_msg = "📋 FORM PROGRESS: #{form_state['filledCount']}/#{form_state['totalFields']} form fields are filled. "
          
          # List filled fields
          if form_state['filledFields']&.any?
            filled_names = form_state['filledFields'].map { |f| f['label'].present? ? f['label'] : (f['name'].present? ? f['name'] : f['type']) }.compact.uniq
            context_msg += "Already filled: #{filled_names.join(', ')}. "
          end
          
          # List empty fields that need to be filled
          if form_state['emptyFields']&.any?
            empty_fields_list = form_state['emptyFields'].map do |f|
              label = f['label'].present? ? f['label'] : (f['name'].present? ? f['name'] : f['type'])
              selector = f['selector'] || ''
              "#{label}#{selector.present? ? " (#{selector})" : ''}"
            end.compact.uniq
            context_msg += "Still need to fill: #{empty_fields_list.join(', ')}. DO NOT re-type into already filled fields. Focus ONLY on empty fields."
          end
          
          dynamic_context = "\n#{context_msg}\n"
        end
      elsif step_result[:search_results_detected]
        new_element_count = step_result[:refreshed_element_count] || 0
        context_msg = "🚨 SEARCH RESULTS DETECTED: After typing, search results appeared with #{new_element_count} new clickable elements. "
        context_msg += "You MUST click one of these result elements NOW. Do NOT type again or press Enter. "
        context_msg += "Look for element IDs in the VISIBLE INTERACTIVE ELEMENTS that match your search goal."
        dynamic_context = "\n#{context_msg}\n"
      elsif step_result[:revealed_new_elements]
        new_element_count = step_result[:refreshed_element_count] || step_result[:new_element_texts]&.length || 0
        new_element_texts = step_result[:new_element_texts] || []
        
        context_msg = "STATE UPDATE: You just opened a menu or modal. "
        context_msg += "#{new_element_count} new elements appeared. " if new_element_count > 0
        context_msg += "Focus on these new elements"
        if new_element_texts.any?
          context_msg += ": #{new_element_texts.first(5).join(', ')}"
        end
        context_msg += "."
        
        dynamic_context = "\n#{context_msg}\n"
      end
    end
    
    # Add visual change context if available
    visual_context = ""
    if visual_change_info
      visual_context = "\n#{visual_change_info}\n"
    end
    
    # Add action history context
    action_history_section = action_history_context || ""
    
    # Build current goal context for the prompt - dynamically updated based on progress
    goal_progress_section = ""
    if current_goal && progress
      current_major = current_goal[:major]
      current_minor = current_goal[:minor]
      goal_progress_section = "\n🎯 CURRENT GOAL PROGRESS (Step #{step_number || '?'}):\n"
      goal_progress_section += "   Overall Progress: #{progress[:overall_percentage]}% complete\n"
      goal_progress_section += "   Major Goals: #{progress[:completed_major_count]}/#{progress[:total_major_goals]} completed\n"
      goal_progress_section += "   Minor Goals: #{progress[:completed_minor_count]}/#{progress[:total_minor_goals]} completed\n"
      goal_progress_section += "\n   🎯 YOUR CURRENT TASK (What you need to do NOW):\n"
      goal_progress_section += "   Major Goal #{current_major[:id]}: #{current_major[:description]}\n"
      goal_progress_section += "   Minor Goal #{current_minor[:id]}: #{current_minor[:description]}\n"
      goal_progress_section += "\n   ⚡ ACTION REQUIRED: Complete this minor goal: #{current_minor[:description]}\n"
      goal_progress_section += "   This will help you progress toward: #{current_major[:description]}\n"
      
      # Show what's been completed to give context
      completed_minors = []
      @goal_breakdown[:major_goals].each do |mg|
        mg[:minor_goals].each do |mig|
          if mig[:status] == :completed
            completed_minors << "Minor #{mig[:id]}: #{mig[:description]}"
          end
        end
      end
      
      if completed_minors.any?
        goal_progress_section += "\n   ✅ Already Completed (do NOT repeat these):\n"
        completed_minors.last(5).each do |completed|
          goal_progress_section += "      ✓ #{completed}\n"
        end
      end
      
      # Show what's next after current goal
      remaining_minors = current_major[:minor_goals].select { |mig| mig[:status] == :pending && mig[:id] > current_minor[:id] }
      if remaining_minors.any?
        goal_progress_section += "\n   📋 Next Steps After This:\n"
        remaining_minors.first(3).each do |next_minor|
          goal_progress_section += "      → Minor #{next_minor[:id]}: #{next_minor[:description]}\n"
        end
      end
      
      goal_progress_section += "\n"
    elsif progress
      # No current goal but we have progress - might be all goals complete or issue
      goal_progress_section = "\n🎯 GOAL PROGRESS:\n"
      goal_progress_section += "   Overall Progress: #{progress[:overall_percentage]}% complete\n"
      goal_progress_section += "   Major Goals: #{progress[:completed_major_count]}/#{progress[:total_major_goals]} completed\n"
      goal_progress_section += "   Minor Goals: #{progress[:completed_minor_count]}/#{progress[:total_minor_goals]} completed\n"
      goal_progress_section += "   Status: Working toward overall goal completion\n\n"
    end
    
    prompt = <<~USER
      #{strategic_section}
      #{forbidden_section}
      ORIGINAL GOAL: #{@goal}
      #{goal_progress_section}
      #{task_context}
      CURRENT URL: #{current_url}
      #{context_section}
      #{dynamic_context}
      #{form_fields_context}
      #{action_history_section}
      #{visual_context}
      VISIBLE INTERACTIVE ELEMENTS#{in_nested_context ? " (Nested Context - Depth: #{@orchestrator_state.context[:nested_action_depth]})" : ""}:
      #{prioritized_elements.join("\n")}
      
      RECENT HISTORY:
      #{recent_history.join("\n")}
      #{suggestions_section}
      
      YOUR THINKING:
      #{has_new_elements_message ? "⚠️ New menu appeared! Look for the NEW element IDs above.\n" : ""}
      #{has_search_results_message ? "🚨 CRITICAL: Search results appeared! You MUST click a result from the dropdown. Do NOT type again or press Enter. Look for element IDs that match the result text in the VISIBLE INTERACTIVE ELEMENTS above.\n" : ""}
      #{in_nested_context ? "🔄 NESTED ACTION CONTEXT: You're currently in a nested workflow (modal/dropdown/menu opened). Complete the nested action before moving on.\n" : ""}
      #{in_nested_context ? "   Examples of nested workflows:\n" : ""}
      #{in_nested_context ? "   - Dropdown opened → Select an option from the dropdown\n" : ""}
      #{in_nested_context ? "   - Modal opened → Fill form fields in modal, then submit/close\n" : ""}
      #{in_nested_context ? "   - Menu opened → Click an option from the menu\n" : ""}
      #{in_nested_context ? "   Nested actions are part of completing your current minor goal. Do not exit nested context until the nested workflow is complete.\n" : ""}
      1. Review your ORIGINAL GOAL and CURRENT GOAL PROGRESS above - you are working on: #{current_goal ? current_goal[:minor][:description] : "the overall goal"}
      2. #{in_nested_context ? "🔄 You're in a nested action (depth: #{@orchestrator_state.context[:nested_action_depth]}) - focus on completing the nested workflow first.\n   " : ""}Check RECENT ACTIONS TAKEN above - pay special attention to ❌ FAILED and ⏭️ SKIPPED actions
      3. Do NOT repeat any action that failed or was skipped - those elements/approaches don't work
      4. Review the visual change feedback to see if your previous actions had an effect
      5. Scan the VISIBLE INTERACTIVE ELEMENTS list above#{in_nested_context ? " - elements marked with '🔄 NESTED:' are from the nested context and should be prioritized" : ""}
      6. Find an element ID (element_0, element_1, etc.) that helps complete your CURRENT MINOR GOAL#{in_nested_context ? " or complete the nested workflow (look for elements marked '🔄 NESTED:')" : ""}
      7. Make sure this element is NOT in the forbidden list above
      8. Use that EXACT element ID in your action
      9. State what you expect to happen in "expected_outcome"
      10. #{has_search_results_message ? "IF you just typed in search and results appeared: CLICK a result element ID that matches your search goal. Do NOT type again." : ""}
      11. #{in_nested_context ? "🔄 NESTED WORKFLOW PRIORITY: You MUST complete the nested action before moving to other goals. Look for elements marked '🔄 NESTED:' in the list above.\n   " : ""}If you've tried multiple approaches and none worked, consider using 'read_screen' to get a fresh view of the page
      
      CRITICAL RULES:
      - You MUST use element IDs like "element_5", NOT text like "Guides" or "Search"
      - Each line in the elements list starts with an element ID (element_0, element_1, etc.)
      - Only TYPE into 'input' or 'textarea' tags
      - Don't repeat the same element ID twice in a row
      - If the DOM seems empty or broken, use tool: "read_screen" to capture visual elements via OCR
      - After completing your goal, use tool: "finish"
      - 🚨 AFTER TYPING IN SEARCH: If search results/dropdown appears, you MUST click a result. Do NOT type again or press Enter. Look for new element IDs that match the result text.
      - 🔄 LOOP PREVENTION: Review the "RECENT ACTIONS TAKEN" section above. Do NOT repeat the same action you just tried. If your previous action didn't work, try a different element or approach.
      #{visual_change_info ? "- 📸 VISUAL ANALYSIS: #{visual_change_info}" : ""}
      
      #{persona_method_preferences}
      
      Respond with JSON:
      #{action_schema}
    USER

    # Build messages array with optional screenshot context
    messages = [
      { role: "system", content: @persona.system_prompt }
    ]
    
    # Include screenshots for visual analysis - especially important for seeing UI changes
    # ALWAYS prioritize the current screenshot as it shows the most recent state
    user_content = prompt
    if current_screenshot && current_screenshot.present? && current_screenshot.length > 100
      if previous_screenshot && previous_screenshot.present? && previous_screenshot.length > 100
        log("🖼️ Including previous and current screenshots for visual comparison (Step #{step_number || '?'})", type: :info)
        log("   Previous screenshot: #{previous_screenshot.length} chars, Current: #{current_screenshot.length} chars", type: :info)
        
        # Enhance prompt with visual comparison instructions
        enhanced_prompt = prompt + "\n\n📸 VISUAL ANALYSIS INSTRUCTIONS:\nYou have TWO screenshots:\n1. PREVIOUS STEP screenshot (before your last action) - shows what the page looked like before\n2. CURRENT STEP screenshot (after your last action) - shows the CURRENT STATE of the page\n\nCompare these screenshots to see:\n- What changed after your previous action?\n- Did your action have the expected effect?\n- What new UI elements appeared?\n- Are you making progress toward completing your CURRENT MINOR GOAL?\n- Is the page in the state you expected?\n\nUse this visual feedback to decide your next action. The CURRENT screenshot shows the most recent state - base your decision on what you see there.\n"
        
        # Use vision API with both screenshots to analyze what changed
        user_content = [
          { type: "text", text: enhanced_prompt },
          {
            type: "image_url",
            image_url: {
              url: "data:image/png;base64,#{previous_screenshot}",
              detail: "low"
            }
          },
          {
            type: "image_url",
            image_url: {
              url: "data:image/png;base64,#{current_screenshot}",
              detail: "high"
            }
          }
        ]
      else
        log("🖼️ Including current screenshot for visual context (Step #{step_number || '?'}) - #{current_screenshot.length} chars", type: :info)
        
        # Just include current screenshot - this is the most important one
        enhanced_prompt = prompt + "\n\n📸 VISUAL ANALYSIS:\nYou have a screenshot of the CURRENT STATE of the page. Use this to:\n- See what elements are visible on the page\n- Understand the current page layout and content\n- Identify interactive elements that might help complete your CURRENT MINOR GOAL\n- Make decisions based on the actual visual state, not just DOM text\n"
        
        user_content = [
          { type: "text", text: enhanced_prompt },
          {
            type: "image_url",
            image_url: {
              url: "data:image/png;base64,#{current_screenshot}",
              detail: "high"
            }
          }
        ]
      end
      
      messages << {
        role: "user",
        content: user_content
      }
    else
      log("⚠️ No valid screenshot available for visual analysis (current: #{current_screenshot&.length || 0} chars)", type: :warning)
      messages << { role: "user", content: prompt }
    end
    
    response = @client.chat(
      parameters: {
        model: "gpt-4o",
        messages: messages,
        response_format: { type: "json_object" },
        temperature: 0.7
      }
    )

    JSON.parse(response.dig("choices", 0, "message", "content"))
  rescue JSON::ParserError => e
    log("⚠️ Failed to parse OpenAI response: #{e.message}", type: :error)
    { "tool" => "give_up", "parameters" => { "reason" => "Invalid response from AI" } }
  rescue => e
    if e.message.include?("429") || e.message.include?("rate limit")
      log("⚠️ Rate limit hit, waiting 10 seconds before retry...", type: :warning)
      sleep(10)
      retry
    elsif e.message.include?("401") || e.message.include?("Unauthorized")
      log("⚠️ OpenAI API key invalid or missing. Using fallback action.", type: :warning)
      { 
        "tool" => "read_screen", 
        "thought" => "Unable to use AI due to API authentication issue. Reading screen for context.",
        "parameters" => {} 
      }
    else
      log("⚠️ OpenAI API error: #{e.class} - #{e.message}. Using fallback action.", type: :error)
      { 
        "tool" => "read_screen", 
        "thought" => "AI service unavailable. Reading screen for context.",
        "parameters" => {} 
      }
    end
  end

  def execute_action(action, dom_snapshot: nil, screenshot_base64: nil, initial_dom_count: 0, dom_elements: [])
    thought = action["thought"] || "No thought provided"
    expected_outcome = action["expected_outcome"] || "No expectation stated"
    tool = action["tool"]
    params = action["parameters"] || {}
    feedback = []

    log("🤔 Thought: #{thought}")
    log("🎯 Expected Outcome: #{expected_outcome}")
    log("👉 Action: #{tool}")

    @history << thought
    
    # Track action for loop detection - include option for select actions
    action_key = case tool
    when "select"
      "#{tool}_#{params['element_id']}_#{params['option']}"
    when "click", "hover", "type"
      "#{tool}_#{params['element_id']}"
    else
      tool
    end
    # Action is already recorded in orchestrator_state.record_action

    # Phase 1: Capture initial DOM hash for state tracking
    previous_dom_hash = @previous_dom_hash
    previous_url = @browser_service.current_url

    step_result = {
      thought: thought,
      tool: tool,
      parameters: params,
      url_before: previous_url,
      url_after: nil,
      feedback: [],
      screenshot_base64: screenshot_base64
    }

    begin
      case tool
      when "click"
        element_id = params["element_id"]
        element_info = @element_map[element_id]
        unless element_info
          @orchestrator_state.mark_element_failed(element_id) if element_id
          raise "Element ID not found: #{element_id}"
        end

        if @expanded_elements.include?(element_id)
          recent_new_elements = @history.reverse.find { |h| h.include?("IMPORTANT: New menu appeared") }
          feedback_msg = if recent_new_elements
            "You already clicked this and it opened. #{recent_new_elements}"
          else
            "This element was already clicked and expanded. Look at the NEW element IDs in the visible elements list and click one of those instead."
          end
          log("⚠️ #{feedback_msg}", type: :warning)
          step_result[:feedback] << feedback_msg
          @history << "FEEDBACK: #{feedback_msg}"
          raise feedback_msg
        end

        if element_info.is_a?(Hash)
          selectors = element_info[:selectors] || []
          element_text = element_info[:text]
          above_fold = element_info[:above_fold]
        else
          selectors = [element_info]
          element_text = nil
          above_fold = true
        end
        
        original_element = dom_elements.find { |el| el.start_with?(element_id) }
        semantic_parent = if original_element
          parts = original_element.split(" | ")
          parts.find { |p| p.start_with?("semantic-parent=") }&.gsub(/^semantic-parent="/, "")&.gsub(/"$/, "")
        end
        
        in_menu = semantic_parent&.downcase&.include?("nav") || semantic_parent&.downcase&.include?("menu")
        
        if in_menu && !above_fold && @persona.tech_literacy < 7
          log("🔄 Element is in a menu but not visible, attempting to scroll first...", type: :info)
          begin
            selectors.each do |sel|
              begin
                @browser_service.scroll_to_element(sel.to_s.strip)
                log("✓ Scrolled to element", type: :success)
                break
              rescue
                next
              end
            end
          rescue => e
            log("⚠️ Could not scroll to element: #{e.message}", type: :warning)
          end
        elsif @persona.tech_literacy < 5 && !above_fold
          feedback_msg = "I can't see that element yet, I need to scroll down to find it"
          log("⚠️ #{feedback_msg}", type: :warning)
          step_result[:feedback] << feedback_msg
          raise feedback_msg
        end
        
        selectors = selectors.compact.reject { |s| s.to_s.strip.empty? }
        if selectors.empty?
          @orchestrator_state.mark_element_failed(element_id) if element_id
          raise "No valid selectors found for element #{element_id}"
        end
        
        selector_used = nil
        click_success = false
        previous_url = @browser_service.current_url

        selectors.each do |sel|
          sel_str = sel.to_s.strip
          next if sel_str.empty?
          next if sel_str == "a" && selectors.length > 1
          
          begin
            if sel_str.start_with?("coordinates(")
              log("🖱️ Clicking at coordinates: #{sel_str}")
            else
              log("🖱️ Trying selector: #{sel_str}")
            end
            @browser_service.click_element(sel_str)
            selector_used = sel_str
            click_success = true
            break
          rescue => e
            log("  ❌ Failed: #{e.message}", type: :error)
            @orchestrator_state.mark_element_failed(element_id) if element_id
            
            # Special handling: If clicking a search container DIV fails, try to find and click button inside it
            if sel_str.include?('search') && (sel_str.include?('div') || sel_str.include?('.navigation__search') || sel_str.include?('.homepage-header__search'))
              log("  🔍 Search container detected, trying JavaScript interaction...", type: :info)
              begin
                browser_instance = @browser_service.instance_variable_get(:@browser)
                # Escape the selector for JavaScript properly
                escaped_selector = sel_str.gsub('\\', '\\\\').gsub('"', '\\"').gsub("'", "\\'")
                
                # Step 1: Trigger hover events and wait for button to appear
                browser_instance.evaluate(<<~JAVASCRIPT)
                  (function() {
                    const container = document.querySelector("#{escaped_selector}");
                    if (container) {
                      container.dispatchEvent(new MouseEvent('mouseenter', { bubbles: true, cancelable: true }));
                      container.dispatchEvent(new MouseEvent('mouseover', { bubbles: true, cancelable: true }));
                      container.dispatchEvent(new MouseEvent('focus', { bubbles: true, cancelable: true }));
                    }
                  })();
                JAVASCRIPT
                
                sleep(0.8) # Wait longer for dynamic content/button to appear
                
                # Step 2: Find and click the button - look DEEPER inside container
                result = browser_instance.evaluate(<<~JAVASCRIPT)
                  (function() {
                    try {
                      const container = document.querySelector("#{escaped_selector}");
                      
                      // Look for button inside container - check ALL descendants recursively
                      let button = null;
                      if (container) {
                        // Get ALL buttons inside container (deep search)
                        const allButtonsInContainer = Array.from(container.querySelectorAll('button'));
                        
                        // Try exact matches first
                        button = allButtonsInContainer.find(btn => 
                          btn.classList.contains('mdn-search-button')
                        ) ||
                        allButtonsInContainer.find(btn => {
                          const dataId = (btn.getAttribute('data-glean-id') || '').toLowerCase();
                          return dataId.includes('quick-search') || dataId.includes('search');
                        }) ||
                        allButtonsInContainer.find(btn => {
                          const title = (btn.getAttribute('title') || '').toLowerCase();
                          return title === 'search the site' || title.includes('search');
                        }) ||
                        // Look for any button with search-related classes/attributes
                        allButtonsInContainer.find(btn => {
                          const cls = (btn.className || '').toLowerCase();
                          const title = (btn.getAttribute('title') || '').toLowerCase();
                          const dataId = (btn.getAttribute('data-glean-id') || '').toLowerCase();
                          const ariaLabel = (btn.getAttribute('aria-label') || '').toLowerCase();
                          return cls.includes('search') || 
                                 title.includes('search') || 
                                 dataId.includes('search') || 
                                 ariaLabel.includes('search');
                        }) ||
                        // Last resort: any visible button in container
                        allButtonsInContainer.find(btn => {
                          const rect = btn.getBoundingClientRect();
                          return rect.width > 0 && rect.height > 0;
                        });
                      }
                      
                      // If not found in container, search document-wide with same strategies
                      if (!button) {
                        button = document.querySelector('button.mdn-search-button') ||
                                 document.querySelector('button[data-glean-id*="quick-search"]') ||
                                 document.querySelector('button[data-glean-id*="search"]') ||
                                 document.querySelector('button[data-glean-id*="Search"]') ||
                                 document.querySelector('button[title="Search the site"]') ||
                                 document.querySelector('button[title*="Search"]') ||
                                 document.querySelector('button[title*="search"]') ||
                                 document.querySelector('button[aria-label*="Search"]') ||
                                 document.querySelector('button[aria-label*="search"]') ||
                                 // Comprehensive search by all attributes
                                 Array.from(document.querySelectorAll('button')).find(btn => {
                                   const cls = (btn.className || '').toLowerCase();
                                   const title = (btn.getAttribute('title') || '').toLowerCase();
                                   const dataId = (btn.getAttribute('data-glean-id') || '').toLowerCase();
                                   const ariaLabel = (btn.getAttribute('aria-label') || '').toLowerCase();
                                   return cls.includes('mdn-search') || 
                                          cls.includes('search-button') ||
                                          title === 'search the site' ||
                                          title.includes('search') || 
                                          dataId.includes('quick-search') ||
                                          dataId.includes('search') || 
                                          ariaLabel.includes('search');
                                 });
                      }
                      
                      if (button) {
                        const rect = button.getBoundingClientRect();
                        const style = window.getComputedStyle(button);
                        // Check if button is visible (even if very small, it might be there)
                        if (rect.width > 0 && rect.height > 0 && style.display !== 'none' && style.visibility !== 'hidden') {
                          button.scrollIntoView({ behavior: 'auto', block: 'center' });
                          button.click();
                          return true;
                        }
                      }
                      
                      // Button might not exist yet - check if container clickable elements appeared
                      if (container) {
                        // Look for ANY clickable element that appeared (SVG icons, links, etc)
                        const clickables = container.querySelectorAll('svg, [role="button"], a, [onclick]');
                        for (let el of clickables) {
                          const rect = el.getBoundingClientRect();
                          const style = window.getComputedStyle(el);
                          if (rect.width > 0 && rect.height > 0 && style.display !== 'none') {
                            el.click();
                            return true;
                          }
                        }
                      }
                      
                      // Try to find search input in modals/overlays (search UI might have appeared)
                      const searchInputs = document.querySelectorAll('input[type="search"], input[placeholder*="Search"], input[placeholder*="search"], input[aria-label*="Search"], input[aria-label*="search"]');
                      for (let input of searchInputs) {
                        const style = window.getComputedStyle(input);
                        if (style.display !== 'none' && input.offsetWidth > 0) {
                          input.focus();
                          input.scrollIntoView({ behavior: 'auto', block: 'center' });
                          return true; // Search input found and focused
                        }
                      }
                      
                      // Check Shadow DOM - look for custom elements with shadow roots (e.g., mdn-search-button)
                      if (container) {
                        // Find custom elements that might have shadow DOM (mdn-search-button, etc.)
                        const customElements = container.querySelectorAll('mdn-search-button, [is*="search"], *[shadowroot]');
                        for (let customEl of customElements) {
                          // Try to access shadowRoot (works for open shadow DOM)
                          if (customEl.shadowRoot) {
                            const shadowButton = customEl.shadowRoot.querySelector('button.mdn-search-button, button[title*="Search"], button[data-glean-id*="search"]');
                            if (shadowButton) {
                              const rect = shadowButton.getBoundingClientRect();
                              if (rect.width > 0 && rect.height > 0) {
                                shadowButton.scrollIntoView({ behavior: 'auto', block: 'center' });
                                shadowButton.click();
                                return true;
                              }
                            }
                          }
                        }
                        
                        // Also check if container itself has shadowRoot (less common)
                        if (container.shadowRoot) {
                          const shadowButton = container.shadowRoot.querySelector('button.mdn-search-button, button[title*="Search"]');
                          if (shadowButton) {
                            shadowButton.click();
                            return true;
                          }
                        }
                      }
                      
                      // Also search document-wide for custom elements with shadow DOM
                      const allCustomSearchElements = document.querySelectorAll('mdn-search-button, mdn-homepage-search');
                      for (let customEl of allCustomSearchElements) {
                        if (customEl.shadowRoot) {
                          const shadowButton = customEl.shadowRoot.querySelector('button.mdn-search-button, button[title*="Search"], button[data-glean-id*="search"], button.mdn-homepage-search');
                          if (shadowButton) {
                            const rect = shadowButton.getBoundingClientRect();
                            if (rect.width > 0 && rect.height > 0) {
                              shadowButton.scrollIntoView({ behavior: 'auto', block: 'center' });
                              shadowButton.click();
                              return true;
                            }
                          }
                        }
                      }
                      
                      // Last resort: try keyboard shortcuts (Ctrl+K or /) to open search
                      if (container) {
                        // Try Ctrl+K (common search shortcut)
                        const ctrlKEvent = new KeyboardEvent('keydown', {
                          key: 'k',
                          code: 'KeyK',
                          ctrlKey: true,
                          bubbles: true,
                          cancelable: true
                        });
                        document.dispatchEvent(ctrlKEvent);
                        
                        // Also try / key
                        const slashEvent = new KeyboardEvent('keydown', {
                          key: '/',
                          code: 'Slash',
                          bubbles: true,
                          cancelable: true
                        });
                        document.dispatchEvent(slashEvent);
                        
                        // Also click container
                        container.click();
                        return true;
                      }
                      
                      return false;
                    } catch (e) {
                      return false;
                    }
                  })();
                JAVASCRIPT
                
                if result == true
                  log("  ✅ JavaScript interaction successful!", type: :success)
                  selector_used = sel_str
                  click_success = true
                  
                  # Wait longer for search UI to fully render
                  sleep(1.2)
                  
                  # Check if search input appeared after the interaction
                  begin
                    browser_instance = @browser_service.instance_variable_get(:@browser)
                    search_result = browser_instance.evaluate(<<~JAVASCRIPT)
                      (function() {
                        // Look for visible search inputs
                        const inputs = document.querySelectorAll('input[type="search"], input[placeholder*="Search"], input[placeholder*="search"], input[aria-label*="Search"], input[aria-label*="search"], input[class*="search"]');
                        for (let input of inputs) {
                          const style = window.getComputedStyle(input);
                          const rect = input.getBoundingClientRect();
                          if (style.display !== 'none' && style.visibility !== 'hidden' && rect.width > 0 && rect.height > 0) {
                            return { 
                              found: true, 
                              placeholder: input.placeholder || '',
                              type: input.type || 'text',
                              visible: true
                            };
                          }
                        }
                        
                        // Look for search buttons that might have appeared
                        const buttons = document.querySelectorAll('button.mdn-search-button, button[title*="Search"], button[title*="search"]');
                        for (let btn of buttons) {
                          const style = window.getComputedStyle(btn);
                          const rect = btn.getBoundingClientRect();
                          if (style.display !== 'none' && style.visibility !== 'hidden' && rect.width > 0 && rect.height > 0) {
                            return { 
                              found: true, 
                              buttonFound: true,
                              title: btn.getAttribute('title') || '',
                              visible: true
                            };
                          }
                        }
                        
                        return { found: false };
                      })();
                    JAVASCRIPT
                    
                    if search_result && search_result['found']
                      if search_result['buttonFound']
                        log("  🔍 Search button appeared! Found: #{search_result['title']}", type: :success)
                        step_result[:feedback] << "Search button appeared - try clicking search containers again"
                      else
                        log("  🔍 Search input appeared! Placeholder: #{search_result['placeholder']}", type: :success)
                        step_result[:feedback] << "Search UI opened - search input is now available"
                        step_result[:revealed_new_elements] = true
                      end
                    else
                      log("  ⚠️ Search UI did not appear after interaction", type: :warning)
                      step_result[:feedback] << "Clicked search container but search UI did not appear - may need different approach"
                    end
                  rescue => e
                    log("  ⚠️ Could not check for search UI: #{e.message}", type: :warning)
                  end
                  
                  break
                else
                  log("  ⚠️ JavaScript interaction failed - button not found or not clickable", type: :warning)
                end
              rescue => inner_e
                log("  ⚠️ JavaScript execution error: #{inner_e.message}", type: :warning)
              end
            end
            
            next
          end
        end

        # PHASE 1 FALLBACK: If CSS selectors failed, try coordinate clicking
        unless click_success
          geometry = @geometry_map[element_id]
          if geometry
            log("⚠️ DOM click failed. Resorting to visual click at coordinates [#{geometry['centerX'] || geometry[:centerX]}, #{geometry['centerY'] || geometry[:centerY]}]", type: :warning)
            if @browser_service.click_at_safe_center(geometry)
              click_success = true
              selector_used = "coordinates(#{geometry['centerX'] || geometry[:centerX]},#{geometry['centerY'] || geometry[:centerY]})"
              log("  ✅ Coordinate click successful!", type: :success)
              step_result[:feedback] << "Used coordinate fallback to click element"
            else
              log("  ❌ Coordinate click also failed", type: :error)
            end
          else
            log("  ❌ No geometry data available for coordinate fallback", type: :error)
          end
        end
        
        unless click_success
          raise "Could not click element with any selector: #{selectors.map(&:to_s).join(', ')}. Coordinate fallback also unavailable."
        end

        sleep(0.5)
        new_url = @browser_service.current_url
        step_result[:url_after] = new_url
        step_result[:selector] = selector_used
        step_result[:element_text] = element_text
        
        browser_instance = @browser_service.instance_variable_get(:@browser)
        
        # Extract tag from original_element for submit button detection
        element_tag = original_element&.split(" | ")&.[](1) || ""
        
        # Check if we clicked a submit button and detect form submission
        is_submit_button = original_element&.include?('[submit]') || 
                        original_element&.include?('type="submit"') ||
                        element_tag == "button" && (element_text&.downcase&.include?('submit') || selector_used&.include?('submit'))
        
        if is_submit_button
          # Wait a bit for form submission to process
          sleep(1.5) # Longer wait for form submission
          
          previous_url_for_check = previous_url || @browser_service.current_url
          
          # Check for form submission results
          form_submission_result = browser_instance.evaluate(<<~JAVASCRIPT, previous_url_for_check)
            (function(previousUrl) {
              const currentUrl = window.location.href;
              // Check if URL changed (form submitted successfully)
              const urlChanged = currentUrl !== previousUrl;
              
              // Check for success/error messages
              const successMessages = document.querySelectorAll('[class*="success"], [class*="thank"], [id*="success"], [id*="thank"], .alert-success, .message-success, [role="alert"][class*="success"]');
              const errorMessages = document.querySelectorAll('[class*="error"], [class*="invalid"], [id*="error"], .alert-error, .message-error, [class*="captcha"], [role="alert"][class*="error"]');
              
              // Check if form still exists (might have been replaced with success message)
              const form = document.querySelector('form');
              const formStillVisible = form && window.getComputedStyle(form).display !== 'none';
              
              // Check for validation errors
              const validationErrors = document.querySelectorAll('[class*="validation"], [class*="invalid"], input:invalid, textarea:invalid');
              
              // Check page content for success indicators
              const pageText = document.body.innerText.toLowerCase();
              const hasSuccessText = pageText.includes('thank you') || pageText.includes('success') || pageText.includes('submitted') || pageText.includes('received');
              
              return {
                urlChanged: urlChanged,
                currentUrl: currentUrl,
                previousUrl: previousUrl,
                successMessageCount: successMessages.length,
                errorMessageCount: errorMessages.length,
                formStillVisible: formStillVisible,
                validationErrorCount: validationErrors.length,
                hasCaptchaError: Array.from(errorMessages).some(el => el.textContent.toLowerCase().includes('captcha')),
                hasSuccessText: hasSuccessText,
                sampleMessages: Array.from(successMessages).slice(0, 3).map(m => m.textContent.trim().substring(0, 100))
              };
            })();
          JAVASCRIPT
          
          if form_submission_result
            step_result[:form_submission_result] = form_submission_result
            
            if form_submission_result['urlChanged']
              log("✅ Form submission successful - URL changed", type: :success)
              step_result[:feedback] << "Form submitted successfully - page navigated"
              step_result[:form_submitted] = true
              step_result[:url_after] = form_submission_result['currentUrl'] # Update URL after form submission
            elsif form_submission_result['successMessageCount'] > 0 || form_submission_result['hasSuccessText']
              log("✅ Form submission successful - success message appeared", type: :success)
              step_result[:feedback] << "Form submitted successfully - success message displayed"
              step_result[:form_submitted] = true
              if form_submission_result['sampleMessages']&.any?
                step_result[:feedback] << "Success message: #{form_submission_result['sampleMessages'].first}"
              end
            elsif form_submission_result['hasCaptchaError']
              log("🛑 CAPTCHA detected - stopping audit", type: :error)
              log("⚠️ Please disable bot detection on your website to run audits", type: :warning)
              step_result[:feedback] << "CAPTCHA detected - audit stopped"
              step_result[:form_captcha_required] = true
              @captcha_error_detected = true
              @form_submission_attempted = true
              
              # Stop the audit immediately - raise exception to break out of loop
              @final_status = { 
                status: AuditStatuses::FAILED, 
                reason: "CAPTCHA detected. Please disable bot detection on your website to run audits.",
                captcha_detected: true
              }
              @audit&.update(status: AuditStatuses::FAILED, final_result: @final_status)
              broadcast_status("Failed: CAPTCHA detected")
              raise "CAPTCHA detected - audit stopped"
            elsif form_submission_result['errorMessageCount'] > 0
              log("⚠️ Form submission had errors", type: :warning)
              step_result[:feedback] << "Form submission returned error messages"
              step_result[:form_has_errors] = true
            elsif !form_submission_result['formStillVisible']
              log("✅ Form disappeared - likely submitted successfully", type: :success)
              step_result[:feedback] << "Form disappeared after submission - likely successful"
              step_result[:form_submitted] = true
            else
              log("⚠️ Form submission status unclear - form still visible", type: :warning)
              step_result[:feedback] << "Form submission status unclear - may need verification"
            end
          end
        end
        
        # Check if we clicked a checkbox and verify its state changed
        checkbox_state = browser_instance.evaluate(<<~JAVASCRIPT)
          (function() {
            const checkboxes = document.querySelectorAll('input[type="checkbox"]');
            const states = [];
            for (let cb of checkboxes) {
              states.push({
                checked: cb.checked,
                id: cb.id || '',
                name: cb.name || '',
                value: cb.value || ''
              });
            }
            return {
              count: checkboxes.length,
              states: states,
              allChecked: Array.from(checkboxes).every(cb => cb.checked),
              anyChecked: Array.from(checkboxes).some(cb => cb.checked)
            };
          })();
        JAVASCRIPT
        
        if checkbox_state && checkbox_state['count'] > 0
          step_result[:checkbox_state] = checkbox_state
          step_result[:all_checkboxes_checked] = checkbox_state['allChecked']
          log("📋 Checkbox state: #{checkbox_state['count']} checkboxes, all checked: #{checkbox_state['allChecked']}", type: :info)
          
          # If goal involves checking checkboxes, this is a success signal
          if @goal.downcase.include?('checkbox') && checkbox_state['allChecked']
            step_result[:potential_goal_completion] = true
            step_result[:feedback] << "All checkboxes are now checked - goal may be complete"
            log("✅ All checkboxes checked - goal completion likely!", type: :success)
          end
        end

        # If we just successfully interacted with a search container via JavaScript,
        # immediately rescan for newly appeared search elements
        if selector_used&.include?('search') && selector_used&.include?('div')
          log("  🔄 Rescanning DOM for search UI that appeared...", type: :info)
          begin
            browser_instance = @browser_service.instance_variable_get(:@browser)
            sleep(1.5) # Give search UI more time to fully render (modals can be slow)
            
            # Try keyboard shortcuts to open search if click didn't work
            # Many sites use Ctrl+K or / to open search
            browser_instance.keyboard.type([:control, 'k'])
            sleep(0.3)
            browser_instance.keyboard.type('/')
            sleep(0.5)
            
            # CRITICAL: Bypass cache to get fresh DOM after modal opened
            new_dom_elements = DomDistiller.distill(browser_instance, use_cache: false)
            new_dom_elements = new_dom_elements['elements'] || new_dom_elements[:elements] || new_dom_elements if new_dom_elements.is_a?(Hash)
            
            # Also check directly for visible search inputs via JavaScript
            # Enhanced to handle modals, dialogs, and Shadow DOM
            search_input_found = browser_instance.evaluate(<<~JAVASCRIPT)
              (function() {
                // First, check if there's already a focused input (most reliable)
                const active = document.activeElement;
                if (active && active.tagName === 'INPUT') {
                  const rect = active.getBoundingClientRect();
                  if (rect.width > 50 && rect.height > 10) {
                    return { 
                      found: true, 
                      placeholder: active.placeholder || '',
                      selector: active.id ? '#' + active.id : 'input:focus',
                      tagName: active.tagName,
                      focused: true,
                      method: 'active_element'
                    };
                  }
                }
                
                // Check for modals/dialogs that might contain search inputs
                const modalSelectors = [
                  'dialog[open] input',
                  '[role="dialog"] input',
                  '.modal input',
                  '.search-modal input',
                  '.search-overlay input',
                  '[class*="modal"] input[type="search"]',
                  '[class*="modal"] input[type="text"]',
                  '[class*="search"] input'
                ];
                
                for (let selector of modalSelectors) {
                  try {
                    const inputs = document.querySelectorAll(selector);
                    for (let input of inputs) {
                      const style = window.getComputedStyle(input);
                      const rect = input.getBoundingClientRect();
                      if (style.display !== 'none' && style.visibility !== 'hidden' && rect.width > 50 && rect.height > 10) {
                        input.focus();
                        return { 
                          found: true, 
                          placeholder: input.placeholder || '',
                          selector: input.id ? '#' + input.id : selector,
                          tagName: input.tagName,
                          focused: document.activeElement === input,
                          method: 'modal_search'
                        };
                      }
                    }
                  } catch(e) {}
                }
                
                // Standard input search
                const inputs = document.querySelectorAll('input[type="search"], input[type="text"], input[placeholder*="Search"], input[placeholder*="search"], input[aria-label*="Search"], input[aria-label*="search"], input.search-input, input[class*="search"]');
                for (let input of inputs) {
                  const style = window.getComputedStyle(input);
                  const rect = input.getBoundingClientRect();
                  if (style.display !== 'none' && style.visibility !== 'hidden' && rect.width > 50 && rect.height > 10) {
                    input.focus();
                    return { 
                      found: true, 
                      placeholder: input.placeholder || '',
                      selector: input.id ? '#' + input.id : (input.className ? '.' + input.className.split(' ')[0] : 'input'),
                      tagName: input.tagName,
                      focused: document.activeElement === input,
                      method: 'standard_search'
                    };
                  }
                }
                
                // Last resort: any visible text input
                const allInputs = document.querySelectorAll('input:not([type="hidden"]):not([type="submit"]):not([type="button"]):not([type="checkbox"]):not([type="radio"])');
                for (let input of allInputs) {
                  const style = window.getComputedStyle(input);
                  const rect = input.getBoundingClientRect();
                  // Check if it's in viewport and visible
                  if (style.display !== 'none' && style.visibility !== 'hidden' && 
                      rect.width > 50 && rect.height > 10 && rect.top > 0 && rect.top < window.innerHeight) {
                    input.focus();
                    return { 
                      found: true, 
                      placeholder: input.placeholder || '',
                      selector: input.id ? '#' + input.id : 'input',
                      tagName: input.tagName,
                      focused: document.activeElement === input,
                      method: 'any_visible_input'
                    };
                  }
                }
                
                return { found: false };
              })();
            JAVASCRIPT
            
            if search_input_found && search_input_found['found']
              log("  ✅ Found visible search input! Placeholder: '#{search_input_found['placeholder']}' (method: #{search_input_found['method']})", type: :success)
              step_result[:feedback] << "Search modal opened - search input is now visible and focused. Use TYPE action with the search input element."
              step_result[:revealed_new_elements] = true
              step_result[:search_input_ready] = true
              
              # Add the search input to elements if not already present
              search_input_selector = search_input_found['selector']
              unless new_dom_elements.any? { |e| e.include?('input') && e.downcase.include?('search') }
                # Add a manual entry for the search input
                new_element_id = "element_search_input"
                new_element_string = "#{new_element_id} | input | #{search_input_selector} | \"Search\" | [search input] | position-y=\"100\" | above-fold"
                new_dom_elements << new_element_string
                log("  ✅ Added search input to element list: #{new_element_id}", type: :success)
              end
              
              @element_map = parse_dom_elements(new_dom_elements)
              @history << "IMPORTANT: Search modal is now open! There is a search input field visible and focused. Use the TYPE tool to enter your search query."
            elsif new_dom_elements && new_dom_elements.length > dom_elements.length
              search_inputs = new_dom_elements.select { |e| e.include?('input') && (e.downcase.include?('search') || e.include?('[search')) }
              if search_inputs.any?
                log("  ✅ Found #{search_inputs.length} search input(s) after interaction!", type: :success)
                step_result[:feedback] << "Search UI opened successfully - search input is now available"
                step_result[:revealed_new_elements] = true
                @element_map = parse_dom_elements(new_dom_elements)
                dom_elements = new_dom_elements
              end
            else
              log("  ⚠️ No search input found after click", type: :warning)
              step_result[:feedback] << "Click did not reveal search input - try a different approach"
            end
          rescue => e
            log("  ⚠️ Could not rescan DOM: #{e.message}", type: :warning)
          end
        end

        if selector_used&.include?('href="#') && new_url == previous_url
          feedback_msg = "This is an anchor link that doesn't navigate anywhere. Look for actual interactive elements (buttons, inputs, or links that go to other pages)."
          log("⚠️ #{feedback_msg}", type: :warning)
          step_result[:feedback] << feedback_msg
          @history << "FEEDBACK: #{feedback_msg}"
        elsif new_url == previous_url
          # Phase 1: Check DOM hash for state changes (even if URL didn't change)
          browser_instance = @browser_service.instance_variable_get(:@browser)
          new_dom_result = DomDistiller.distill(browser_instance, use_cache: false)
          new_dom_elements = new_dom_result.is_a?(Hash) ? (new_dom_result['elements'] || []) : (new_dom_result || [])
          new_dom_hash = new_dom_result.is_a?(Hash) ? (new_dom_result['content_hash'] || new_dom_result[:content_hash]) : nil
          
          # Logic Change: IF url_changed? -> Success (Navigation)
          # ELSIF checkbox state changed? -> Success (Checkbox interaction)
          # ELSIF dom_hash changed significantly? -> Success (UI State Change)
          # ELSE -> Failure (Nothing happened)
          
          # Check for checkbox state changes (even if DOM hash unchanged)
          checkbox_state_changed = step_result[:checkbox_state] && step_result[:checkbox_state]['count'] > 0
          
          # Check for form progress (fields being filled)
          form_progress_detected = step_result[:form_progress] || step_result[:form_near_complete]
          
          # Check for form submission
          form_submitted = step_result[:form_submitted]
          
          if form_submitted
            # Form was submitted - this is definitely progress
            feedback_msg = "Form submitted successfully"
            if step_result[:form_submission_result] && step_result[:form_submission_result]['urlChanged']
              feedback_msg += " - page navigated"
            end
            log("✅ #{feedback_msg}", type: :success)
            step_result[:feedback] << feedback_msg
            step_result[:dom_hash_changed] = true
            @element_map = parse_dom_elements(new_dom_elements)
            @previous_dom_hash = new_dom_hash if new_dom_hash
          elsif checkbox_state_changed
            feedback_msg = "Checkbox state detected: #{step_result[:checkbox_state]['count']} checkboxes"
            if step_result[:all_checkboxes_checked]
              feedback_msg += " - All checkboxes are checked"
            end
            log("✅ #{feedback_msg}", type: :success)
            step_result[:feedback] << feedback_msg
            step_result[:dom_hash_changed] = true # Treat checkbox changes as state changes
            @element_map = parse_dom_elements(new_dom_elements)
            @previous_dom_hash = new_dom_hash if new_dom_hash
          elsif form_progress_detected
            # Form fields were filled - this is progress even if DOM hash unchanged
            form_state = step_result[:form_state]
            if form_state
              completion_percent = form_state['completionPercent'] || 0
              feedback_msg = "Form progress detected: #{form_state['filledCount']}/#{form_state['totalFields']} fields filled (#{completion_percent}%)"
              log("✅ #{feedback_msg}", type: :success)
              step_result[:feedback] << feedback_msg
              step_result[:dom_hash_changed] = true # Treat form progress as state changes
              @element_map = parse_dom_elements(new_dom_elements)
              @previous_dom_hash = new_dom_hash if new_dom_hash
            end
          elsif new_dom_hash && previous_dom_hash && new_dom_hash != previous_dom_hash
            # DOM hash changed - UI state changed (modal/menu opened)
            new_count = new_dom_elements.length - initial_dom_count
            new_element_info = new_dom_elements[initial_dom_count..-1].map do |e| 
              parts = e.split(' | ')
              elem_id = parts[0]
              text = parts.find { |p| p.start_with?('"') && p.end_with?('"') }
              display = text&.gsub('"', '') || parts[1] || elem_id
              "#{elem_id} (#{display})"
            end.compact.first(8)
            
            feedback_msg = "UI state changed! Click revealed new content (hash changed). #{new_count > 0 ? "#{new_count} new elements: #{new_element_info.join(', ')}" : "Modal or menu likely opened."}"
            log("✅ #{feedback_msg}", type: :success)
            step_result[:feedback] << feedback_msg
            
            # Track that a menu was opened
            menu_key = selector_used || element_id
            @orchestrator_state.context[:menu_states][menu_key] = :open
            step_result[:revealed_new_elements] = true
            step_result[:new_element_texts] = new_element_info if new_element_info.any?
            step_result[:dom_hash_changed] = true
            @expanded_elements.add(element_id)
            
            @element_map = parse_dom_elements(new_dom_elements)
            @previous_dom_hash = new_dom_hash
          elsif new_dom_elements.length > initial_dom_count + 3
            # Fallback: Element count increased significantly
            new_count = new_dom_elements.length - initial_dom_count
            new_element_info = new_dom_elements[initial_dom_count..-1].map do |e| 
              parts = e.split(' | ')
              elem_id = parts[0]
              text = parts.find { |p| p.start_with?('"') && p.end_with?('"') }
              display = text&.gsub('"', '') || parts[1] || elem_id
              "#{elem_id} (#{display})"
            end.compact.first(8)
            
            feedback_msg = "Click revealed #{new_count} new elements: #{new_element_info.join(', ')}"
            log("✅ #{feedback_msg}", type: :success)
            step_result[:feedback] << feedback_msg
            
            menu_key = selector_used || element_id
            @orchestrator_state.context[:menu_states][menu_key] = :open
            step_result[:revealed_new_elements] = true
            step_result[:new_element_texts] = new_element_info
            @expanded_elements.add(element_id)
            
            @element_map = parse_dom_elements(new_dom_elements)
            @previous_dom_hash = new_dom_hash if new_dom_hash
          else
            # No change detected - failure
            feedback_msg = "URL did not change and UI state appears unchanged - element may not be interactive"
            log("⚠️ #{feedback_msg}", type: :warning)
            step_result[:feedback] << feedback_msg
            step_result[:action_failed] = true
          end
        else
          base_url_before = previous_url.split("?").first
          base_url_after = new_url.split("?").first
          
          if base_url_before == base_url_after && new_url.include?("?")
            feedback_msg = "URL changed with query parameter - potential completion signal"
            log("✅ #{feedback_msg}", type: :success)
            step_result[:feedback] << feedback_msg
            step_result[:needs_verification] = true
          else
            feedback_msg = "Successfully navigated to new page"
            log("📍 #{feedback_msg}")
            step_result[:feedback] << feedback_msg
            
            # Track navigation in context memory
            page_title = new_url.split('/').last.gsub(/[-_]/, ' ').capitalize
            @orchestrator_state.context[:navigation_path] << page_title
          end
        end
      when "type"
        element_id = params["element_id"]
        text = params["text"]
        raise "Text not provided" unless text
        
        # Special handling for focused_input - type directly into the currently focused element
        if element_id == "focused_input" || element_id == "element_search_input"
          log("🖊️ Typing directly into focused/search input: '#{text}'", type: :info)
          browser_instance = @browser_service.instance_variable_get(:@browser)
          
          # Type into the focused element (but DON'T press Enter yet - wait to see if results appear)
          browser_instance.keyboard.type(text)
          sleep(@persona.wait_for_results_timeout) # Persona-based wait time
          
          # Use UIChangeDetector to check for various UI changes
          ui_changes = UIChangeDetector.detect_changes(
            browser_instance,
            change_types: @persona.ui_change_detection_types
          )
          
          if ui_changes[:changes_detected]
            log("✅ Search results appeared! DO NOT press Enter - click a result instead", type: :success)
            step_result[:feedback] << "Search results appeared with #{results_check['itemCount']} options - DO NOT submit, click a result"
            step_result[:revealed_new_elements] = true
            step_result[:search_results_detected] = true
            
            # Immediately refresh DOM to capture results
            fresh_result = DomDistiller.distill(browser_instance, use_cache: false)
            if fresh_result.is_a?(Hash)
              fresh_dom_elements = fresh_result['elements'] || fresh_result[:elements] || []
              @geometry_map = fresh_result['geometry_map'] || fresh_result[:geometry_map] || {}
              fresh_content_hash = fresh_result['content_hash'] || fresh_result[:content_hash]
              @previous_dom_hash = fresh_content_hash if fresh_content_hash
            else
              fresh_dom_elements = fresh_result.is_a?(Array) ? fresh_result : []
            end
            
            @element_map = parse_dom_elements(fresh_dom_elements)
            step_result[:refreshed_dom_elements] = fresh_dom_elements
            step_result[:refreshed_element_count] = fresh_dom_elements.length
            
            # Extract result element IDs for the agent
            result_element_ids = []
            if results_check['sampleTexts']&.any?
              results_check['sampleTexts'].each do |sample_text|
                matching_elements = fresh_dom_elements.select do |el|
                  el_text = el.split(' | ').find { |p| p.start_with?('"') }&.gsub('"', '') || ''
                  el_id = el.split(' | ').first
                  sample_lower = sample_text.downcase[0..40]
                  el_lower = el_text.downcase[0..40]
                  (el_lower.include?(sample_lower) || sample_lower.include?(el_lower)) && el_id.start_with?('element_')
                end.map { |el| el.split(' | ').first }
                result_element_ids.concat(matching_elements)
              end
              result_element_ids = result_element_ids.uniq.first(8)
              
              sample_texts = results_check['sampleTexts'].first(5).join(', ')
              @history << "🚨 CRITICAL: Search results appeared! Found #{results_check['itemCount']} options: #{sample_texts}"
              if result_element_ids.any?
                @history << "🚨 ACTION REQUIRED: You MUST click one of these result element IDs NOW: #{result_element_ids.join(', ')}. Do NOT press Enter or type again."
              else
                @history << "🚨 ACTION REQUIRED: You MUST click a result from the dropdown. Look for element IDs matching: #{sample_texts}. Do NOT press Enter or type again."
              end
            end
          else
            # No results found, submit the search
            browser_instance.keyboard.type(:enter)
            step_result[:feedback] << "Typed '#{text}' into focused input and submitted (no autocomplete found)"
            log("✓ Typed: '#{text}' and submitted", type: :success)
          end
          
          step_result[:text_typed] = text
        else
          element_info = @element_map[element_id]
          unless element_info
          @orchestrator_state.mark_element_failed(element_id) if element_id
          raise "Element ID not found: #{element_id}"
        end

          original_element = dom_elements.find { |el| el.start_with?(element_id) }
          tag = original_element&.split(" | ")&.[](1)
          
          # Check if this is a visual element with coordinate selector
          is_visual_input = element_id.include?('visual_input') || 
                           original_element&.include?('[Visual Detection]') ||
                           original_element&.include?('[search input')
        
        # For visual inputs or coordinate-based elements, try typing directly
        if is_visual_input || (element_info.is_a?(Hash) && element_info[:is_coordinate])
          log("🖊️ Typing into visual/coordinate element: #{element_id}", type: :info)
          # For visual elements, click at coordinates first then type
          selectors = element_info.is_a?(Hash) ? (element_info[:selectors] || []) : [element_info]
          selector = selectors.first.to_s
          
          if selector.start_with?("coordinates(")
            match = selector.match(/coordinates\((\d+),(\d+)\)/)
            if match
              x = match[1].to_i
              y = match[2].to_i
              log("🖱️ Clicking at coordinates (#{x}, #{y}) before typing", type: :info)
              @browser_service.click_at_coordinates(x, y)
              sleep(0.3)
            end
          end
          
          # Now type into the focused element
          browser_instance = @browser_service.instance_variable_get(:@browser)
          browser_instance.keyboard.type(text)
          sleep(@persona.wait_for_results_timeout) # Persona-based wait time
          
          # Use UIChangeDetector to check for various UI changes
          ui_changes = UIChangeDetector.detect_changes(
            browser_instance,
            change_types: @persona.ui_change_detection_types
          )
          
          if ui_changes[:changes_detected]
            change_type_name = ui_changes[:change_type].to_s.gsub('_', ' ').capitalize
            log("✅ #{change_type_name} appeared! DO NOT press Enter - interact with results instead", type: :success)
            step_result[:feedback] << "#{change_type_name} appeared with #{ui_changes[:element_count]} options - DO NOT submit, interact with results"
            step_result[:revealed_new_elements] = true
            step_result[:ui_changes_detected] = true
            step_result[:change_type] = ui_changes[:change_type]
            
            # Immediately refresh DOM to capture results
            fresh_result = DomDistiller.distill(browser_instance, use_cache: false)
            if fresh_result.is_a?(Hash)
              fresh_dom_elements = fresh_result['elements'] || fresh_result[:elements] || []
              @geometry_map = fresh_result['geometry_map'] || fresh_result[:geometry_map] || {}
              fresh_content_hash = fresh_result['content_hash'] || fresh_result[:content_hash]
              @previous_dom_hash = fresh_content_hash if fresh_content_hash
            else
              fresh_dom_elements = fresh_result.is_a?(Array) ? fresh_result : []
            end
            
            @element_map = parse_dom_elements(fresh_dom_elements)
            step_result[:refreshed_dom_elements] = fresh_dom_elements
            step_result[:refreshed_element_count] = fresh_dom_elements.length
            
            # Extract result element IDs for the agent
            result_element_ids = []
            if ui_changes[:sample_texts]&.any?
              ui_changes[:sample_texts].each do |sample_text|
                matching_elements = fresh_dom_elements.select do |el|
                  el_text = el.split(' | ').find { |p| p.start_with?('"') }&.gsub('"', '') || ''
                  el_id = el.split(' | ').first
                  sample_lower = sample_text.downcase[0..40]
                  el_lower = el_text.downcase[0..40]
                  (el_lower.include?(sample_lower) || sample_lower.include?(el_lower)) && el_id.start_with?('element_')
                end.map { |el| el.split(' | ').first }
                result_element_ids.concat(matching_elements)
              end
              result_element_ids = result_element_ids.uniq.first(8)
              
              sample_texts = ui_changes[:sample_texts].first(5).join(', ')
              @history << "🚨 CRITICAL: #{change_type_name} appeared! Found #{ui_changes[:element_count]} options: #{sample_texts}"
              if result_element_ids.any?
                @history << "🚨 ACTION REQUIRED: You MUST click one of these result element IDs NOW: #{result_element_ids.join(', ')}. Do NOT press Enter or type again."
              else
                @history << "🚨 ACTION REQUIRED: You MUST interact with the #{change_type_name.downcase}. Look for element IDs matching: #{sample_texts}. Do NOT press Enter or type again."
              end
            end
          else
            browser_instance.keyboard.type(:enter)
            step_result[:feedback] << "Typed '#{text}' into visual element and submitted (no autocomplete found)"
            log("✓ Typed: '#{text}' and submitted", type: :success)
          end
        else
          # Standard element handling - check tag
          # Prevent typing into non-input elements
          if tag == "a"
            feedback_msg = "Cannot type into a link element. You need to find an actual text input or search box (tag: input or textarea)."
            log("⚠️ #{feedback_msg}", type: :warning)
            step_result[:feedback] << feedback_msg
            @history << "FEEDBACK: #{feedback_msg}"
            raise feedback_msg
          elsif ["div", "span", "button", "p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol"].include?(tag)
            element_text = original_element&.split(' | ')&.find { |p| p.start_with?('"') }&.gsub('"', '') || element_id
            feedback_msg = "Cannot type into a #{tag} element. Element #{element_id} (#{element_text}) is a container, not an input field. Try CLICKING it first to reveal a search input, or find an actual input/textarea element."
            log("⚠️ #{feedback_msg}", type: :warning)
            step_result[:feedback] << feedback_msg
            @history << "FEEDBACK: #{feedback_msg}"
            raise feedback_msg
          elsif tag != "input" && tag != "textarea"
            element_text = original_element&.split(' | ')&.find { |p| p.start_with?('"') }&.gsub('"', '') || element_id
            feedback_msg = "Cannot type into a #{tag} element. Only input and textarea elements accept text. Element #{element_id} (#{element_text}) is a #{tag}. Try CLICKING it first if it's a search container."
            log("⚠️ #{feedback_msg}", type: :warning)
            step_result[:feedback] << feedback_msg
            @history << "FEEDBACK: #{feedback_msg}"
            raise feedback_msg
          end

          # Standard typing into input/textarea elements
          if element_info.is_a?(Hash)
            selectors = element_info[:selectors] || []
          else
            selectors = [element_info]
          end
          
          selectors = selectors.compact.reject { |s| s.to_s.strip.empty? }
          if selectors.empty?
          @orchestrator_state.mark_element_failed(element_id) if element_id
          raise "No valid selectors found for element #{element_id}"
        end

          # Check if this field is already filled (prevent duplicate typing)
          browser_instance = @browser_service.instance_variable_get(:@browser)
          field_already_filled = false
          current_field_value = nil
          
          selectors.each do |sel|
            sel_str = sel.to_s.strip
            next if sel_str.empty?
            
            begin
              field_check = browser_instance.evaluate(<<~JAVASCRIPT, sel_str)
                (function(selector) {
                  try {
                    const field = document.querySelector(selector);
                    if (!field) return { found: false };
                    const value = field.value || field.textContent || '';
                    return {
                      found: true,
                      hasValue: value.trim().length > 0,
                      value: value.trim(),
                      name: field.name || field.id || field.getAttribute('aria-label') || '',
                      label: field.closest('label')?.textContent?.trim() || 
                             document.querySelector(`label[for="${field.id}"]`)?.textContent?.trim() || ''
                    };
                  } catch(e) {
                    return { found: false, error: e.message };
                  }
                })();
              JAVASCRIPT
              
              if field_check && field_check['found'] && field_check['hasValue']
                field_already_filled = true
                current_field_value = field_check['value']
                field_name = field_check['label'].present? ? field_check['label'] : (field_check['name'].present? ? field_check['name'] : sel_str)
                
                # Check if this field is in our tracking (check multiple identifiers)
                field_identifiers = [sel_str, field_check['name'], field_check['label']].compact
                filled_form_fields = @orchestrator_state.context[:filled_form_fields] || Set.new
                form_field_values = @orchestrator_state.context[:form_field_values] || {}
                already_tracked = field_identifiers.any? { |key| filled_form_fields.include?(key.to_s) || form_field_values[key.to_s] }
                
                if already_tracked || current_field_value.length > 0
                  feedback_msg = "Field '#{field_name}' is already filled with '#{current_field_value}'. Do NOT type into this field again. Move to the next empty field."
                  log("⚠️ #{feedback_msg}", type: :warning)
                  step_result[:feedback] << feedback_msg
                  @history << "CRITICAL: Field '#{field_name}' already filled with '#{current_field_value}'. DO NOT type into it again. Find an empty field."
                  
                  # Add to forbidden actions
                  # Mark element as failed in orchestrator state instead of old forbidden_actions
                  @orchestrator_state.mark_element_failed(element_id) if element_id
                  @forbidden_actions << "type #{element_id}" unless @forbidden_actions.include?("type #{element_id}")
                  
                  raise feedback_msg
                end
              end
            rescue => e
              # If check fails, continue - we'll try typing anyway
              log("  ⚠️ Could not check field state: #{e.message}", type: :warning)
            end
          end

          selector_used = nil
          type_success = false

          selectors.each do |sel|
            sel_str = sel.to_s.strip
            next if sel_str.empty?
            
            begin
              log("⌨️ Trying selector: #{sel_str}")
              @browser_service.type_text(sel_str, text, delay: @persona.typing_speed)
              selector_used = sel_str
              type_success = true
              
              # Mark this field as filled (using multiple identifiers)
              @orchestrator_state.context[:filled_form_fields] ||= Set.new
              @orchestrator_state.context[:form_field_values] ||= {}
              @orchestrator_state.context[:filled_form_fields].add(sel_str)
              @orchestrator_state.context[:form_field_values][sel_str] = text
              
              # Also mark by element_id to prevent re-typing
              @orchestrator_state.context[:filled_form_fields] ||= Set.new
              @orchestrator_state.context[:form_field_values] ||= {}
              @orchestrator_state.context[:filled_form_fields].add(element_id)
              @orchestrator_state.context[:form_field_values][element_id] = text
              
              log("📝 Marked field as filled: #{sel_str} (value: '#{text}')", type: :info)
              
              break
            rescue => e
              log("  ❌ Failed: #{e.message}", type: :error)
              next
            end
          end

          unless type_success
            raise "Could not type into element with any selector: #{selectors.map(&:to_s).join(', ')}"
          end

          step_result[:selector] = selector_used
          step_result[:text_typed] = text
          step_result[:feedback] << "Text entered successfully"
          log("✓ Typed: '#{text}'", type: :success)
          
          # Check form field state after typing (to detect progress on multi-field forms)
          browser_instance = @browser_service.instance_variable_get(:@browser)
          form_state = browser_instance.evaluate(<<~JAVASCRIPT)
            (function() {
              const form = document.activeElement?.closest('form') || 
                          document.querySelector('form') ||
                          document.querySelector('[role="form"]');
              
              if (!form) return { hasForm: false };
              
              const inputs = form.querySelectorAll('input:not([type="hidden"]):not([type="submit"]):not([type="button"]), textarea, select');
              const filledFields = [];
              const emptyFields = [];
              const fieldDetails = [];
              
              inputs.forEach((input, index) => {
                const value = input.value || input.textContent || '';
                const name = input.name || input.id || input.getAttribute('aria-label') || input.placeholder || '';
                const label = input.closest('label')?.textContent?.trim() || 
                             document.querySelector(`label[for="${input.id}"]`)?.textContent?.trim() ||
                             input.previousElementSibling?.textContent?.trim() ||
                             '';
                const selector = input.id ? `#${input.id}` : (input.name ? `[name="${input.name}"]` : `input:nth-of-type(${index + 1})`);
                const isFilled = value.trim().length > 0;
                
                const fieldInfo = {
                  name: name,
                  label: label,
                  selector: selector,
                  value: value.substring(0, 50),
                  type: input.type || input.tagName.toLowerCase(),
                  isFilled: isFilled
                };
                
                fieldDetails.push(fieldInfo);
                
                if (isFilled) {
                  filledFields.push(fieldInfo);
                } else {
                  emptyFields.push(fieldInfo);
                }
              });
              
              return {
                hasForm: true,
                totalFields: inputs.length,
                filledCount: filledFields.length,
                emptyCount: emptyFields.length,
                filledFields: filledFields,
                emptyFields: emptyFields,
                allFields: fieldDetails,
                completionPercent: inputs.length > 0 ? Math.round((filledFields.length / inputs.length) * 100) : 0
              };
            })();
          JAVASCRIPT
          
          if form_state && form_state['hasForm']
            step_result[:form_state] = form_state
            completion_percent = form_state['completionPercent'] || 0
            filled_count = form_state['filledCount'] || 0
            total_fields = form_state['totalFields'] || 0
            
            # Update persistent form field tracking
            if form_state['filledFields']
              form_state['filledFields'].each do |field|
                # Use multiple identifiers to track the field
                field_identifiers = [
                  field['selector'],
                  field['name'],
                  field['label']
                ].compact
                
                field_identifiers.each do |field_key|
                  next unless field_key && field_key.to_s.length > 0
                  field_key_str = field_key.to_s
                  @orchestrator_state.context[:filled_form_fields] ||= Set.new
                  @orchestrator_state.context[:form_field_values] ||= {}
                  @orchestrator_state.context[:filled_form_fields].add(field_key_str)
                  @orchestrator_state.context[:form_field_values][field_key_str] = field['value'] if field['value']
                end
              end
              
              filled_count = @orchestrator_state.context[:filled_form_fields]&.length || 0
              log("📋 Tracking #{filled_count} filled form fields", type: :info)
            end
            
            log("📋 Form progress: #{filled_count}/#{total_fields} fields filled (#{completion_percent}%)", type: :info)
            step_result[:feedback] << "Form progress: #{filled_count}/#{total_fields} fields filled"
            
            # List which fields are still empty
            if form_state['emptyFields']&.any?
              empty_field_names = form_state['emptyFields'].map { |f| f['label'].present? ? f['label'] : (f['name'].present? ? f['name'] : f['type']) }.compact.uniq
              if empty_field_names.any?
                step_result[:feedback] << "Still need to fill: #{empty_field_names.join(', ')}"
                log("📝 Empty fields remaining: #{empty_field_names.join(', ')}", type: :info)
              end
            end
            
            # If form is mostly complete, this is progress
            if completion_percent >= 75
              step_result[:form_near_complete] = true
              step_result[:feedback] << "Form is nearly complete (#{completion_percent}%)"
              log("✅ Form is #{completion_percent}% complete - good progress!", type: :success)
            elsif completion_percent >= 50
              step_result[:form_progress] = true
              step_result[:feedback] << "Form is #{completion_percent}% complete"
              log("📝 Form is #{completion_percent}% complete", type: :info)
            end
          end
          
          # Check for UI changes (search results, autocomplete, modals, etc.) after typing
          sleep(@persona.wait_for_results_timeout) # Persona-based wait time
          
          # Use UIChangeDetector to check for various UI changes
          ui_changes = UIChangeDetector.detect_changes(
            browser_instance,
            change_types: @persona.ui_change_detection_types
          )
          
          if ui_changes[:changes_detected]
            change_type_name = ui_changes[:change_type].to_s.gsub('_', ' ').capitalize
            log("✅ #{change_type_name} appeared! Found #{ui_changes[:element_count]} items", type: :success)
            step_result[:feedback] << "#{change_type_name} appeared with #{ui_changes[:element_count]} options"
            step_result[:revealed_new_elements] = true
            step_result[:ui_changes_detected] = true
            step_result[:change_type] = ui_changes[:change_type]
            
            # CRITICAL: Immediately refresh DOM to capture the results
            log("🔄 Immediately refreshing DOM to capture #{change_type_name.downcase}...", type: :info)
            sleep(0.3) # Brief wait for results to fully render
            fresh_result = DomDistiller.distill(browser_instance, use_cache: false)
            
            if fresh_result.is_a?(Hash)
              fresh_dom_elements = fresh_result['elements'] || fresh_result[:elements] || []
              @geometry_map = fresh_result['geometry_map'] || fresh_result[:geometry_map] || {}
              fresh_content_hash = fresh_result['content_hash'] || fresh_result[:content_hash]
              @previous_dom_hash = fresh_content_hash if fresh_content_hash
            else
              fresh_dom_elements = fresh_result.is_a?(Array) ? fresh_result : []
            end
            
            @element_map = parse_dom_elements(fresh_dom_elements)
            step_result[:refreshed_dom_elements] = fresh_dom_elements
            step_result[:refreshed_element_count] = fresh_dom_elements.length
            
            # Extract result element IDs for the agent by matching text content
            result_element_ids = []
            if ui_changes[:sample_texts]&.any?
              ui_changes[:sample_texts].each do |sample_text|
                matching_elements = fresh_dom_elements.select do |el|
                  el_text = el.split(' | ').find { |p| p.start_with?('"') }&.gsub('"', '') || ''
                  el_id = el.split(' | ').first
                  sample_lower = sample_text.downcase[0..40]
                  el_lower = el_text.downcase[0..40]
                  (el_lower.include?(sample_lower) || sample_lower.include?(el_lower)) && el_id.start_with?('element_')
                end.map { |el| el.split(' | ').first }
                result_element_ids.concat(matching_elements)
              end
              result_element_ids = result_element_ids.uniq.first(8)
            end
            
            if ui_changes[:sample_texts]&.any?
              sample_texts = ui_changes[:sample_texts].first(5).join(', ')
              @history << "🚨 CRITICAL: #{change_type_name} appeared! Found #{ui_changes[:element_count]} options: #{sample_texts}"
              if result_element_ids.any?
                @history << "🚨 ACTION REQUIRED: You MUST click one of these result element IDs NOW: #{result_element_ids.join(', ')}. Do NOT type again or press Enter."
              else
                @history << "🚨 ACTION REQUIRED: You MUST click a result from the #{change_type_name.downcase}. Look for element IDs in VISIBLE INTERACTIVE ELEMENTS that match: #{sample_texts}. Do NOT type again."
              end
              @history << "🚨 After typing, you MUST interact with the #{change_type_name.downcase}. Do NOT continue typing or press Enter."
            end
          end
        end
        end
      when "hover"
        element_id = params["element_id"]
        element_info = @element_map[element_id]
        unless element_info
          @orchestrator_state.mark_element_failed(element_id) if element_id
          raise "Element ID not found: #{element_id}"
        end

        if element_info.is_a?(Hash)
          selectors = element_info[:selectors] || []
        else
          selectors = [element_info]
        end
        
        selectors = selectors.compact.reject { |s| s.to_s.strip.empty? }
        if selectors.empty?
          @orchestrator_state.mark_element_failed(element_id) if element_id
          raise "No valid selectors found for element #{element_id}"
        end

        selector_used = nil
        hover_success = false
        previous_element_count = initial_dom_count

        selectors.each do |sel|
          sel_str = sel.to_s.strip
          next if sel_str.empty?
          
          begin
            log("🖱️ Hovering over: #{sel_str}")
            @browser_service.hover_element(sel_str)
            selector_used = sel_str
            hover_success = true
            break
          rescue => e
            log("  ❌ Failed: #{e.message}", type: :error)
            next
          end
        end

        unless hover_success
          raise "Could not hover over element with any selector: #{selectors.map(&:to_s).join(', ')}"
        end

        browser_instance = @browser_service.instance_variable_get(:@browser)
        new_dom_result = DomDistiller.distill(browser_instance)
        new_dom_elements = new_dom_result.is_a?(Hash) ? (new_dom_result['elements'] || []) : (new_dom_result || [])
        
        if new_dom_elements.length > previous_element_count + 3
          feedback_msg = "Hover revealed #{new_dom_elements.length - previous_element_count} new interactive elements (dropdown menu appeared)"
          log("✅ #{feedback_msg}", type: :success)
          step_result[:feedback] << feedback_msg
          step_result[:revealed_new_elements] = true
        else
          feedback_msg = "Hover did not reveal additional elements"
          log("⚠️ #{feedback_msg}", type: :warning)
          step_result[:feedback] << feedback_msg
        end

        step_result[:selector] = selector_used
        log("✓ Hovered", type: :success)
      when "select"
        element_id = params["element_id"]
        option = params["option"]
        element_info = @element_map[element_id]
        unless element_info
          @orchestrator_state.mark_element_failed(element_id) if element_id
          raise "Element ID not found: #{element_id}"
        end
        raise "Option not provided" unless option

        if element_info.is_a?(Hash)
          selectors = element_info[:selectors] || []
        else
          selectors = [element_info]
        end
        
        selectors = selectors.compact.reject { |s| s.to_s.strip.empty? }
        if selectors.empty?
          @orchestrator_state.mark_element_failed(element_id) if element_id
          raise "No valid selectors found for element #{element_id}"
        end

        selector_used = nil
        select_success = false

        selectors.each do |sel|
          sel_str = sel.to_s.strip
          next if sel_str.empty?
          
          begin
            log("🔽 Trying to select '#{option}' from: #{sel_str}")
            @browser_service.select_option(sel_str, option)
            selector_used = sel_str
            select_success = true
            break
          rescue => e
            log("  ❌ Failed: #{e.message}", type: :error)
            next
          end
        end

        unless select_success
          raise "Could not select option from element with any selector: #{selectors.map(&:to_s).join(', ')}"
        end

        step_result[:selector] = selector_used
        step_result[:option_selected] = option
        step_result[:feedback] << "Option '#{option}' selected successfully"
        log("✓ Selected: '#{option}'", type: :success)
        
        # Check if the selection completed the goal
        if @goal.downcase.include?("select") && @goal.downcase.include?(option.downcase)
          step_result[:potential_goal_completion] = true
          step_result[:feedback] << "Selected option matches goal - task may be complete"
        end
      when "finish"
        reason = params["reason"] || "Goal achieved"
        log("🤔 Agent claims task is finished: #{reason}")
        log("🔍 Running completion validator...")
        
        browser_instance = @browser_service.instance_variable_get(:@browser)
        page_content = browser_instance.evaluate("document.body.innerText")
        current_url = @browser_service.current_url
        
        recent_steps_for_validation = @steps.last(5).map do |step|
          {
            thought: step[:thought],
            tool: step[:tool],
            url_before: step[:url_before],
            url_after: step[:url_after],
            feedback: step[:feedback]&.join("; ") || ""
          }
        end
        
        # Get current screenshot for visual verification
        current_screenshot = @browser_service.screenshot_base64 rescue nil
        
        validator = CompletionValidator.new(
          goal: @goal,
          current_url: current_url,
          page_content: page_content,
          recent_steps: recent_steps_for_validation,
          strictness: @persona.verification_strictness,
          screenshot_base64: current_screenshot
        )
        
        validation_result = validator.validate
        
        if validation_result[:status] == CompletionStatuses::COMPLETED
          log("✅ Validator confirms completion (confidence: #{validation_result[:confidence]}%): #{validation_result[:reason]}", type: :success)
          @final_status = { status: CompletionStatuses::COMPLETED, reason: validation_result[:reason], validation_status: CompletionStatuses::COMPLETED }
          step_result[:feedback] << "Validated: #{validation_result[:reason]}"
        elsif validation_result[:status] == CompletionStatuses::LIKELY_COMPLETED
          log("✓ Validator marks as likely completed (confidence: #{validation_result[:confidence]}%): #{validation_result[:reason]}", type: :success)
          @final_status = { status: CompletionStatuses::LIKELY_COMPLETED, reason: validation_result[:reason], validation_status: CompletionStatuses::LIKELY_COMPLETED }
          step_result[:feedback] << "Likely completed: #{validation_result[:reason]}"
        else
          log("❌ Validator rejects completion: #{validation_result[:reason]}", type: :warning)
          log("📝 Missing evidence: #{validation_result[:missing_evidence]}", type: :info)
          step_result[:feedback] << "Validation failed: #{validation_result[:missing_evidence]}"
          step_result[:validation_feedback] = validation_result[:missing_evidence]
          
          @history << "FEEDBACK: You said you're done, but validation failed. #{validation_result[:missing_evidence]} Please verify and continue."
        end
      when "read_screen"
        log("👁️ Reading screen with visual detection...", type: :info)
        
        begin
          visual_service = VisualElementDetectionService.new(@browser_service)
          
          ocr_available = defined?(RTesseract) && RTesseract
          log("   OCR available: #{ocr_available ? 'Yes' : 'No'}", type: :info)
          
          visual_elements = visual_service.detect_elements(options: { use_ocr: true, use_vision_api: true })
          
          log("   Raw detection result: #{visual_elements.length} elements", type: :info)
          
          if visual_elements.any?
            log("✓ Found #{visual_elements.length} visual elements", type: :success)
            
            existing_element_ids = dom_elements.map { |e| e.split(' | ').first }.to_set
            new_element_strings = []
            
            visual_elements.each_with_index do |vis_el, idx|
              el_hash = vis_el.is_a?(Hash) ? vis_el : vis_el.to_h
              
              tag = el_hash[:tag] || el_hash['tag'] || 'element'
              text = el_hash[:text] || el_hash['text'] || ''
              selector = el_hash[:selector] || el_hash['selector']
              detection_method = el_hash[:detection_method] || el_hash['detection_method'] || 'ocr'
              
              if selector.nil? || selector.empty?
                vis_pos = el_hash[:visual_position] || {}
                if vis_pos.is_a?(Hash) && vis_pos['x'] && vis_pos['y']
                  selector = "coordinates(#{vis_pos['x']},#{vis_pos['y']})"
                else
                  selector = tag
                end
              end
              
              element_id = nil
              counter = 0
              loop do
                candidate_id = "visual_#{idx}_#{counter}"
                unless existing_element_ids.include?(candidate_id)
                  element_id = candidate_id
                  existing_element_ids.add(candidate_id)
                  break
                end
                counter += 1
              end
              
              detection_note = if detection_method == 'ocr'
                '[OCR Detected]'
              elsif detection_method == 'vision_api'
                '[Visual Detection]'
              else
                '[Visual Detection]'
              end
              
              element_string = "#{element_id} | #{tag} | #{selector} | \"#{text}\" | #{detection_note}"
              new_element_strings << element_string
            end
            
            dom_elements.concat(new_element_strings)
            @element_map = parse_dom_elements(dom_elements)
            
            detected_texts = visual_elements.map { |e| (e[:text] || e['text'] || '').strip }.reject(&:empty?).first(5)
            feedback_msg = "Visual scan complete. I found #{visual_elements.length} text elements"
            feedback_msg += ": #{detected_texts.join(', ')}" if detected_texts.any?
            feedback_msg += ". These elements are now available in the DOM list."
            
            log("✅ #{feedback_msg}", type: :success)
            step_result[:feedback] << feedback_msg
            step_result[:revealed_new_elements] = true
            step_result[:new_element_texts] = new_element_strings.map { |e| e.split(' | ').first }
          else
            feedback_msg = "Visual scan completed but no elements were detected. "
            if !ocr_available
              feedback_msg += "OCR is not available (rtesseract gem may not be installed). "
            end
            feedback_msg += "The page may be completely blank, loading, or visual detection may have failed."
            log("⚠️ #{feedback_msg}", type: :warning)
            step_result[:feedback] << feedback_msg
          end
        rescue => e
          error_msg = "Visual detection failed: #{e.message}"
          log("⚠️ #{error_msg}", type: :error)
          log("   Error class: #{e.class}", type: :error)
          log("   Backtrace: #{e.backtrace.first(3).join("\n   ")}", type: :error) if e.backtrace
          step_result[:feedback] << error_msg
          step_result[:error] = e.message
        end
      when "give_up"
        reason = params["reason"] || "Unable to complete task"
        log("❌ Failed: #{reason}", type: :error)
        @final_status = { status: AuditStatuses::FAILED, reason: reason }
        step_result[:feedback] << reason
      when "trigger_shortcut"
        shortcut = params["shortcut"] || "/"
        log("⌨️ Triggering keyboard shortcut: #{shortcut}", type: :info)
        
        browser_instance = @browser_service.instance_variable_get(:@browser)
        previous_url = @browser_service.current_url
        
        # Map common shortcut strings to key combinations
        case shortcut.downcase
        when "ctrl+k", "cmd+k"
          browser_instance.keyboard.type([:control, 'k'])
        when "/"
          browser_instance.keyboard.type('/')
        when "escape", "esc"
          browser_instance.keyboard.type(:escape)
        when "enter", "return"
          browser_instance.keyboard.type(:enter)
        when "tab"
          browser_instance.keyboard.type(:tab)
        when "ctrl+f", "cmd+f"
          browser_instance.keyboard.type([:control, 'f'])
        when "ctrl+l", "cmd+l"
          browser_instance.keyboard.type([:control, 'l'])
        else
          # Try to send as literal characters
          browser_instance.keyboard.type(shortcut)
        end
        
        sleep(0.8)
        
        # Check if shortcut triggered any UI changes
        new_url = @browser_service.current_url
        if new_url != previous_url
          log("✅ Shortcut triggered navigation", type: :success)
          step_result[:feedback] << "Keyboard shortcut triggered navigation"
        else
          # Check for focused input (common result of search shortcuts)
          focused_check = browser_instance.evaluate(<<~JAVASCRIPT)
            (function() {
              const active = document.activeElement;
              if (active && (active.tagName === 'INPUT' || active.tagName === 'TEXTAREA')) {
                return { 
                  focused: true, 
                  tagName: active.tagName,
                  placeholder: active.placeholder || '',
                  type: active.type || 'text'
                };
              }
              return { focused: false };
            })();
          JAVASCRIPT
          
          if focused_check && focused_check['focused']
            log("✅ Shortcut opened input field! Placeholder: #{focused_check['placeholder']}'", type: :success)
            step_result[:feedback] << "Keyboard shortcut revealed input field - ready for typing"
            step_result[:revealed_new_elements] = true
            @history << "IMPORTANT: Keyboard shortcut revealed an input field (placeholder: '#{focused_check['placeholder']}'). Use TYPE action with element_id 'focused_input' to enter your text."
            
            # Add focused_input to context memory
            @orchestrator_state.context[:focused_input] = focused_check
          else
            # Check if any modal/dialog appeared
            modal_check = browser_instance.evaluate(<<~JAVASCRIPT)
              (function() {
                const modals = document.querySelectorAll('dialog[open], [role="dialog"], .modal, [class*="modal"], [class*="overlay"]');
                for (let modal of modals) {
                  const rect = modal.getBoundingClientRect();
                  const style = window.getComputedStyle(modal);
                  if (rect.width > 100 && rect.height > 100 && style.display !== 'none') {
                    return { found: true, type: 'modal' };
                  }
                }
                return { found: false };
              })();
            JAVASCRIPT
            
            if modal_check && modal_check['found']
              log("✅ Shortcut opened a modal/dialog!", type: :success)
              step_result[:feedback] << "Keyboard shortcut opened a modal - new elements may be available"
              step_result[:revealed_new_elements] = true
            else
              log("⚠️ Shortcut sent but no visible change detected", type: :warning)
              step_result[:feedback] << "Keyboard shortcut sent - check if any UI changed"
            end
          end
        end
        
        step_result[:shortcut_used] = shortcut
      else
        feedback_msg = "Unknown action: #{tool}"
        log("⚠️ #{feedback_msg}", type: :warning)
        step_result[:feedback] << feedback_msg
      end
    rescue => e
      error_msg = "Error executing action: #{e.message}"
      log("⚠️ #{error_msg}", type: :error)
      step_result[:feedback] << error_msg
      step_result[:error] = e.message
    end

    # Phase 2: Record action with MissionPlanner for strategic tracking
    action_success = step_result[:error].nil?
    @mission_planner.record_action(
      action: { tool: tool, element_id: params["element_id"], selector: step_result[:selector] },
      success: action_success,
      details: step_result[:feedback].join("; ")
    )
    
    # Log strategic context if pivoting is needed
    if @mission_planner.should_pivot?
      alternatives = @mission_planner.alternative_strategies.first(3)
      log("🔄 Strategy pivot recommended. Try: #{alternatives.join(', ')}", type: :warning)
      @history << "STRATEGIC HINT: Previous approaches failing. Consider: #{alternatives.join(', ')}"
    end
    
    # CRITICAL: Refresh DOM after actions that may have changed the page
    # This ensures the agent sees the current state for subsequent actions
    if action_success && %w[click type trigger_shortcut select hover].include?(tool)
      begin
        log("🔄 Refreshing DOM after #{tool} action...", type: :info)
        browser_instance = @browser_service.instance_variable_get(:@browser)
        sleep(0.5) # Brief wait for any animations/transitions
        
        fresh_result = DomDistiller.distill(browser_instance, use_cache: false)
        
        if fresh_result.is_a?(Hash)
          fresh_dom_elements = fresh_result['elements'] || fresh_result[:elements] || []
          @geometry_map = fresh_result['geometry_map'] || fresh_result[:geometry_map] || {}
          fresh_content_hash = fresh_result['content_hash'] || fresh_result[:content_hash]
          @previous_dom_hash = fresh_content_hash if fresh_content_hash
        else
          fresh_dom_elements = fresh_result.is_a?(Array) ? fresh_result : []
        end
        
        @element_map = parse_dom_elements(fresh_dom_elements)
        step_result[:refreshed_dom] = true
        step_result[:refreshed_element_count] = fresh_dom_elements.length
        
        # Check if DOM changed significantly
        original_count = dom_elements.length rescue 0
        if fresh_dom_elements.length > original_count + 5
          log("✅ DOM refresh found #{fresh_dom_elements.length - original_count} new elements!", type: :success)
          step_result[:feedback] << "Page updated - #{fresh_dom_elements.length - original_count} new elements appeared"
        elsif fresh_dom_elements.length < original_count - 5
          log("✅ DOM refresh shows #{original_count - fresh_dom_elements.length} elements removed (modal closed?)", type: :success)
          step_result[:feedback] << "Page updated - some elements removed"
        end
        
        # Store the refreshed DOM for next iteration
        step_result[:refreshed_dom_elements] = fresh_dom_elements
      rescue => e
        log("⚠️ DOM refresh failed: #{e.message}", type: :warning)
      end
    end

    # Phase 3: Verify expected outcome
    step_result[:expected_outcome] = expected_outcome
    if expected_outcome && expected_outcome != "No expectation stated"
      outcome_met = false
      outcome_lower = expected_outcome.downcase
      
      # Simple verification: check if expected outcome matches what happened
      if outcome_lower.include?("search") && (step_result[:revealed_new_elements] || step_result[:dom_hash_changed])
        outcome_met = true
        log("✅ Expected outcome met: Search UI appeared", type: :success)
      elsif outcome_lower.include?("menu") && step_result[:revealed_new_elements]
        outcome_met = true
        log("✅ Expected outcome met: Menu opened", type: :success)
      elsif outcome_lower.include?("navigate") && step_result[:url_after] != step_result[:url_before]
        outcome_met = true
        log("✅ Expected outcome met: Navigation occurred", type: :success)
      elsif outcome_lower.include?("modal") && (step_result[:revealed_new_elements] || step_result[:dom_hash_changed])
        outcome_met = true
        log("✅ Expected outcome met: Modal appeared", type: :success)
      elsif !step_result[:action_failed] && action_success
        # If action succeeded and no specific expectation, consider it met
        outcome_met = true
      end
      
      step_result[:outcome_met] = outcome_met
      if !outcome_met && action_success
        log("⚠️ Expected outcome not met: #{expected_outcome}", type: :warning)
        step_result[:feedback] << "Expected outcome not fully met: #{expected_outcome}"
      end
    end

    step_result
  end

  def detect_visual_change(previous_screenshot_base64, current_screenshot_base64)
    return { significant_change: false, change_percent: 0 } unless previous_screenshot_base64 && current_screenshot_base64
    
    begin
      # Decode both screenshots
      prev_data = Base64.decode64(previous_screenshot_base64)
      curr_data = Base64.decode64(current_screenshot_base64)
      
      # Quick size check - significant size difference indicates change
      size_diff = (prev_data.bytesize - curr_data.bytesize).abs
      size_percent = (size_diff.to_f / [prev_data.bytesize, curr_data.bytesize].max * 100).round(2)
      
      # If size difference is significant, likely a visual change
      if size_percent > 10
        return { significant_change: true, change_percent: size_percent, method: 'size_diff' }
      end
      
      # Simple hash comparison - if bytes differ significantly, screen changed
      prev_hash = Digest::MD5.hexdigest(prev_data[0..10000])
      curr_hash = Digest::MD5.hexdigest(curr_data[0..10000])
      
      if prev_hash != curr_hash
        # Estimate change by sampling bytes
        sample_size = [prev_data.bytesize, curr_data.bytesize, 5000].min
        diff_count = (0...sample_size).count { |i| prev_data.getbyte(i) != curr_data.getbyte(i) }
        change_percent = (diff_count.to_f / sample_size * 100).round(2)
        
        # 5% or more difference is considered significant
        { significant_change: change_percent >= 5, change_percent: change_percent, method: 'byte_sample' }
      else
        { significant_change: false, change_percent: 0, method: 'hash_match' }
      end
    rescue => e
      Rails.logger.warn("Visual change detection failed: #{e.message}")
      { significant_change: false, change_percent: 0, error: e.message }
    end
  end

  def select_verification_strategy(goal_analysis)
    context_type = goal_analysis["context_type"]
    action_type = goal_analysis["action_type"]

    temp_context = TaskContext.new(
      goal: @goal,
      goal_analysis: goal_analysis,
      verification_strategy: nil
    )

    case context_type
    when "e-commerce"
      Verification::EcommerceStrategy.new(temp_context)
    when "form"
      Verification::FormStrategy.new(temp_context)
    else
      Verification::AIStrategy.new(temp_context)
    end
  rescue => e
    log("⚠️ Strategy selection failed: #{e.message}, using AI strategy", type: :warning)
    temp_context = TaskContext.new(
      goal: @goal,
      goal_analysis: goal_analysis,
      verification_strategy: nil
    )
    Verification::AIStrategy.new(temp_context)
  end

  def detect_completion_signals(step_result, action)
    signals = @task_context.completion_signals
    url_changed = step_result[:url_after] && step_result[:url_after] != step_result[:url_before]
    
    potential_completion = false
    strong_signal = false
    reason = nil
    
    # Check for visual goals that require screenshot analysis
    is_visual_goal = (
      @goal.downcase.include?('dark mode') ||
      @goal.downcase.include?('theme') ||
      @goal.downcase.include?('toggle') ||
      @goal.downcase.include?('switch') ||
      @goal.downcase.include?('change') ||
      @goal.downcase.include?('visual') ||
      @goal.downcase.include?('appearance') ||
      @goal.downcase.include?('color') ||
      @goal.downcase.include?('mode')
    )
    
    # For visual goals, always trigger verification (which will use screenshot)
    if is_visual_goal
      potential_completion = true
      strong_signal = true
      reason = "Visual goal detected - requires screenshot-based verification"
    end

    if action["tool"] == "finish"
      potential_completion = true
      strong_signal = true
      reason = "Agent marked task as finished"
    elsif url_changed
      previous_url = step_result[:url_before]
      new_url = step_result[:url_after]
      
      signals.each do |signal|
        case signal.downcase
        when /query param/, /query parameter/
          if new_url.include?("?") && previous_url.split("?").first == new_url.split("?").first
            potential_completion = true
            strong_signal = true
            reason = "URL changed with query parameter"
            break
          end
        when /url change/
          potential_completion = true
          reason = "URL changed significantly"
          break
        end
      end
      
      if @task_context.action_type == "add_to_cart" && new_url.include?("?")
        potential_completion = true
        strong_signal = false
        reason = "Add to cart action detected - verification needed to confirm correct item"
      end
    end
    
    # Check if this was a select action that completed the goal
    if action["tool"] == "select" && step_result[:potential_goal_completion]
      potential_completion = true
      strong_signal = true
      reason = "Selected option matches goal criteria"
    end
    
    # Check if checkboxes were all checked (for checkbox-related goals)
    if step_result[:all_checkboxes_checked] && @goal.downcase.include?('checkbox')
      potential_completion = true
      strong_signal = true
      reason = "All checkboxes are checked"
    end
    
    # Check if form was submitted (for form-related goals)
    if step_result[:form_submitted] && (@goal.downcase.include?('form') || @goal.downcase.include?('submit') || @goal.downcase.include?('fill'))
      potential_completion = true
      strong_signal = true
      reason = "Form submitted successfully"
    # Check if form progress was made (for form-related goals)
    elsif step_result[:form_near_complete] && (@goal.downcase.include?('form') || @goal.downcase.include?('submit') || @goal.downcase.include?('fill'))
      potential_completion = true
      strong_signal = true
      form_state = step_result[:form_state]
      if form_state
        reason = "Form is #{form_state['completionPercent']}% complete - ready for submission"
      else
        reason = "Form is nearly complete"
      end
    elsif step_result[:form_progress] && (@goal.downcase.include?('form') || @goal.downcase.include?('fill'))
      potential_completion = true
      strong_signal = false
      form_state = step_result[:form_state]
      if form_state
        reason = "Form progress: #{form_state['filledCount']}/#{form_state['totalFields']} fields filled"
      else
        reason = "Form fields are being filled"
      end
    end

    { potential_completion: potential_completion, strong_signal: strong_signal, reason: reason }
  end

  def check_goal_text_on_page(browser_instance)
    return nil unless browser_instance
    
    begin
      # Extract key phrases from the goal (remove common words)
      goal_words = @goal.downcase.split(/\s+/).reject { |w| %w[find go to navigate click the a an and or but].include?(w) }
      goal_phrases = []
      
      # Create meaningful phrases (2-4 words)
      goal_words.each_cons(2) { |pair| goal_phrases << pair.join(" ") }
      goal_words.each_cons(3) { |triple| goal_phrases << triple.join(" ") } if goal_words.length >= 3
      goal_phrases << goal_words.join(" ") if goal_words.length <= 5 # Full goal if short
      
      # Get page text
      page_text = browser_instance.evaluate("document.body.innerText.toLowerCase()")
      page_html = browser_instance.evaluate("document.body.innerHTML.toLowerCase()")
      
      # Check for exact goal text match (case insensitive)
      if page_text.include?(@goal.downcase) || page_html.include?(@goal.downcase)
        return @goal
      end
      
      # Check for key phrases from goal
      goal_phrases.each do |phrase|
        if phrase.length > 10 && (page_text.include?(phrase) || page_html.include?(phrase))
          return phrase
        end
      end
      
      nil
    rescue => e
      log("⚠️ Error checking goal text: #{e.message}", type: :warning)
      nil
    end
  end

  def check_captcha_or_bot_detection(browser_instance)
    return nil unless browser_instance
    
    begin
      result = browser_instance.evaluate(<<~JAVASCRIPT)
        (function() {
          const bodyText = document.body.innerText.toLowerCase();
          const bodyHTML = document.body.innerHTML.toLowerCase();
          
          // Check for captcha indicators
          const captchaIndicators = [
            'captcha',
            'verify you are human',
            'verify you\'re human',
            'i\'m not a robot',
            'prove you\'re human',
            'bot detection',
            'cloudflare',
            'hcaptcha',
            'recaptcha',
            'security check',
            'please verify',
            'verify your identity'
          ];
          
          // Check page text
          for (let indicator of captchaIndicators) {
            if (bodyText.includes(indicator) || bodyHTML.includes(indicator)) {
              return { detected: true, message: `Found "${indicator}" on page`, type: 'captcha' };
            }
          }
          
          // Check for common captcha iframe/div selectors
          const captchaSelectors = [
            'iframe[src*="recaptcha"]',
            'iframe[src*="hcaptcha"]',
            'div[id*="captcha"]',
            'div[class*="captcha"]',
            '[data-sitekey]', // reCAPTCHA site key
            '.g-recaptcha',
            '#captcha',
            '[id*="hcaptcha"]'
          ];
          
          for (let selector of captchaSelectors) {
            try {
              const element = document.querySelector(selector);
              if (element) {
                const style = window.getComputedStyle(element);
                const rect = element.getBoundingClientRect();
                // Check if element is visible
              if (style.display !== 'none' && style.visibility !== 'hidden' && rect.width > 0 && rect.height > 0) {
                return { detected: true, message: `Found visible captcha element: ${selector}`, type: 'captcha' };
              }
            }
          }
          
          return { detected: false };
        })();
      JAVASCRIPT
      
      if result && result['detected']
        return { message: result['message'], type: result['type'] }
      end
      
      nil
    rescue => e
      log("⚠️ Error checking for captcha: #{e.message}", type: :warning)
      nil
    end
  end

  def generate_ux_feedback_from_completed_audit
    return nil unless @audit

    log("🎨 Initializing UX feedback service with completed audit data...", type: :info)
    
    begin
      # Reload to ensure we have latest audit data
      @audit.reload
      
      # Get all steps from database (complete audit results)
      db_steps = @audit.audit_steps.order(:step_number).map do |step|
        {
          thought: step.thought,
          tool: step.tool_used,
          parameters: step.parameters || {},
          url_before: step.url_before,
          url_after: step.url_after,
          feedback: step.feedback ? step.feedback.split("; ") : []
        }
      end
      
      # Use database steps (complete results) instead of in-memory @steps
      # UX Feedback Agent is always the same persona across all audits
      ux_feedback_persona = AgentPersona.new(:ux_feedback_agent)
      ux_service = UxFeedbackService.new(
        audit: @audit,
        goal: @goal,
        steps: db_steps,
        final_status: @final_status,
        url: @url,
        persona: ux_feedback_persona
      )
      
      log("🎨 Calling UX feedback service to analyze #{db_steps.length} completed test steps...", type: :info)
      feedback = ux_service.generate_feedback
      
      if feedback && feedback["error"]
        log("⚠️ UX feedback service returned an error: #{feedback['error']}", type: :warning)
      elsif feedback
        log("✅ UX feedback generated successfully from completed audit", type: :success)
      else
        log("⚠️ UX feedback service returned nil", type: :warning)
      end
      
      feedback
    rescue => e
      log("❌ Exception in UX feedback generation: #{e.class} - #{e.message}", type: :error)
      log("   #{e.backtrace.first(5).join("\n   ")}", type: :error)
      {
        "error" => "#{e.class}: #{e.message}",
        "generated_at" => Time.current.iso8601
      }
    end
  end

  def update_audit_with_ux_feedback(ux_feedback)
    unless @audit
      puts "⚠️ No audit record - cannot save UX feedback"
      return
    end
    
    unless ux_feedback
      puts "⚠️ No UX feedback provided - nothing to save"
      return
    end

    log("💾 Saving UX feedback to database...", type: :info)
    
    begin
      @audit.reload
      current_result = (@audit.final_result || {}).deep_dup
      current_result["ux_feedback"] = ux_feedback
      
      if @audit.update(final_result: current_result)
        log("✅ UX feedback saved to audit ##{@audit.id}", type: :success)
        puts "✅ UX feedback saved successfully"
      else
        log("❌ Failed to save UX feedback: #{@audit.errors.full_messages.join(', ')}", type: :error)
        puts "❌ Failed to save: #{@audit.errors.full_messages.join(', ')}"
      end
      
      broadcast_ux_feedback_ready
    rescue => e
      log("❌ Exception saving UX feedback: #{e.class} - #{e.message}", type: :error)
      puts "❌ Exception: #{e.class} - #{e.message}"
      puts e.backtrace.first(5).join("\n")
    end
  end

  def broadcast_ux_feedback_ready
    unless @audit
      puts "⚠️ No audit record - cannot broadcast UX feedback"
      return
    end

    begin
      log("📡 Preparing to broadcast UX feedback...", type: :info)
      puts "📡 Broadcasting UX feedback..."
      
      @audit.reload
      ux = @audit.final_result&.dig("ux_feedback")
      
      unless ux
        log("⚠️ No UX feedback found in audit final_result to broadcast", type: :warning)
        puts "⚠️ No UX feedback in final_result"
        return
      end

      log("📡 Rendering UX feedback partial...", type: :info)
      
      html = ApplicationController.render(
        partial: "audits/ux_feedback_section",
        locals: { audit: @audit, ux: ux }
      )
      
      if html.nil? || html.empty?
        log("⚠️ Rendered HTML is empty", type: :warning)
        puts "⚠️ Rendered HTML is empty"
        return
      end

      log("📡 Sending Turbo Stream broadcast...", type: :info)
      puts "📡 Sending broadcast to channel: audits:#{@audit.to_gid_param}"
      
      Turbo::StreamsChannel.broadcast_replace_to(
        @audit,
        target: "ux_feedback_container",
        html: html
      )
      
      log("✅ UX feedback broadcast sent successfully", type: :success)
      puts "✅ Broadcast sent - HTML length: #{html.length} chars"
    rescue => e
      log("❌ Error broadcasting UX feedback: #{e.class} - #{e.message}", type: :error)
      log("   #{e.backtrace.first(5).join("\n   ")}", type: :error)
      puts "❌ Broadcast error: #{e.class} - #{e.message}"
      puts e.backtrace.first(5).join("\n")
    end
  end

  def build_results
    {
      persona: {
        name: @persona.name,
        key: @persona.instance_variable_get(:@key),
        tech_literacy: @persona.tech_literacy,
        patience_level: @persona.patience_level
      },
      goal: @goal,
      url: @url,
      final_status: @final_status,
      steps: @steps,
      total_steps: @steps.length,
      thought_history: @history
    }
  end

  def log(message, type: :info)
    emoji = case type
    when :success then "✅"
    when :error then "❌"
    when :warning then "⚠️"
    when :info then "ℹ️"
    else ""
    end
    
    stdout_message = "[#{@persona.name}] #{emoji} #{message}"
    puts stdout_message
    STDOUT.flush  # Force flush to ensure output appears immediately
    
    return unless @audit
    
    # Escape HTML but preserve emojis and basic formatting
    escaped_message = ERB::Util.html_escape(message)
    
    formatted_message = "<div class='log-line log-#{type}'>[#{@persona.name}] #{emoji} #{escaped_message}</div>"
    
    begin
      return unless @audit
      
      # Reload audit to ensure we have the latest state
      @audit.reload rescue nil
      
      channel_name = @audit.to_gid_param
      puts "📡 Broadcasting log to channel: #{channel_name}, target: mission_logs, audit_id: #{@audit.id}"
      STDOUT.flush
      
      # Use Turbo Streams broadcast - this creates proper Turbo Stream HTML
      Turbo::StreamsChannel.broadcast_append_to(
        @audit,
        target: "mission_logs",
        html: formatted_message
      )
      
      puts "✅ Log broadcast sent successfully"
      STDOUT.flush
    rescue => e
      puts "❌ Failed to broadcast log: #{e.class} - #{e.message}"
      puts e.backtrace.first(5).join("\n")
      STDOUT.flush
      # Still output to stdout even if broadcast fails
    end
  end

  def broadcast_status(status_html)
    return unless @audit
    Turbo::StreamsChannel.broadcast_update_to(
      @audit,
      target: "audit_status",
      html: ERB::Util.html_escape(status_html)
    )
  end

  def save_step(step_result, step_number, dom_snapshot: nil, screenshot_base64: nil)
    unless @audit
      puts "⚠️ save_step called but @audit is nil!"
      return nil
    end
    
    begin
      @audit.reload
      
      if @audit.status == AuditStatuses::CANCELLED
        log("⚠️ Audit cancelled, skipping step save", type: :warning)
        puts "⚠️ Audit #{@audit.id} is cancelled, not saving step"
        return nil
      end
      
      log("💾 Saving step #{step_number} to database...", type: :info)
      puts "💾 [save_step] Audit ID: #{@audit.id}, Step: #{step_number}"
      puts "💾 [save_step] Thought: #{(step_result[:thought] || 'nil')[0..50]}"
      puts "💾 [save_step] Tool: #{step_result[:tool]}"
      puts "💾 [save_step] Screenshot length: #{(screenshot_base64 || '').length} chars"
      
      step = @audit.audit_steps.create!(
        step_number: step_number,
        thought: step_result[:thought],
        tool_used: step_result[:tool],
        parameters: step_result[:parameters] || {},
        url_before: step_result[:url_before],
        url_after: step_result[:url_after],
        feedback: step_result[:feedback]&.join("; "),
        dom_snapshot: dom_snapshot,
        screenshot_base64: screenshot_base64
      )
      
      puts "✅ Step #{step_number} saved successfully with ID: #{step.id}"
      log("✅ Step #{step_number} saved to database (ID: #{step.id})", type: :success)
      
      # Reload step to ensure screenshot_base64 is available (important for broadcasting)
      step.reload
      
      # Broadcast step update via Turbo Streams for live UI updates
      # This happens immediately so the UI updates in real-time as each step completes
      puts "📡 About to broadcast step #{step_number} with screenshot length: #{(step.screenshot_base64 || '').length} chars"
      broadcast_step_update(step)
      
      # Force a reload to verify it was saved
      @audit.reload
      puts "✅ Verified: Audit now has #{@audit.audit_steps.count} steps"
      
      step
    rescue => e
      error_msg = "❌ Failed to save step: #{e.class} - #{e.message}"
      log(error_msg, type: :error)
      puts error_msg
      puts "Backtrace:"
      puts e.backtrace.first(10).join("\n")
      nil
    end
  end
  
  def broadcast_step_update(step)
    return unless @audit && step
    
    log("📡 Broadcasting step #{step.step_number} to UI...", type: :info)
    puts "📡 Broadcasting step #{step.step_number} with screenshot: #{step.screenshot_base64.present? ? 'YES' : 'NO'}"
    puts "📡 Step feedback: #{step.feedback.present? ? step.feedback[0..100] : 'NONE'}"
    
    begin
      channel_name = @audit.to_gid_param
      puts "📡 Broadcasting step #{step.step_number} to channel: #{channel_name}"
      
      # Always reload to ensure screenshot_base64 is loaded from database
      # Use select to explicitly load the screenshot_base64 column
      step.reload
      
      # Double-check by reading directly from database if needed
      if step.screenshot_base64.blank? || step.screenshot_base64.length < 100
        db_step = AuditStep.select(:id, :screenshot_base64).find(step.id)
        if db_step.screenshot_base64.present? && db_step.screenshot_base64.length > 100
          puts "📡 Screenshot found in direct DB query, updating step object"
          step.screenshot_base64 = db_step.screenshot_base64
        end
      end
      
      # Verify screenshot is present before rendering
      has_screenshot = step.screenshot_base64.present? && step.screenshot_base64.length > 100
      puts "📡 Step #{step.step_number} screenshot check: present=#{step.screenshot_base64.present?}, length=#{(step.screenshot_base64 || '').length}"
      
      if !has_screenshot && step.screenshot_base64.present? && step.screenshot_base64.length < 100
        puts "⚠️ Screenshot seems too short (#{step.screenshot_base64.length} chars), might be invalid"
      end
      
      # Use ApplicationController to render partials
      html_log_line = ApplicationController.render(
        partial: "audits/step_log_line",
        locals: { step: step }
      )
      
      html_step_details = ApplicationController.render(
        partial: "audits/step_details",
        locals: { step: step }
      )
      
      puts "📡 Step log line HTML length: #{html_log_line&.length || 0} chars"
      puts "📡 Step details HTML length: #{html_step_details&.length || 0} chars"
      puts "📡 Step details includes screenshot tag: #{html_step_details.include?('<img') ? 'YES' : 'NO'}"
      puts "📡 Step details includes data:image: #{html_step_details.include?('data:image/png;base64') ? 'YES' : 'NO'}"
      
      # If screenshot should be present but isn't in HTML, log warning
      if has_screenshot && !html_step_details.include?('data:image/png;base64')
        puts "⚠️ WARNING: Screenshot is present in step but missing from rendered HTML!"
      end
      
      # Broadcast new step to mission logs (append)
      Turbo::StreamsChannel.broadcast_append_to(
        @audit,
        target: "mission_logs",
        html: html_log_line
      )
      puts "✅ Step log line broadcast sent"
      
      # Broadcast new chat message (append to chat)
      begin
        html_chat_message = ApplicationController.render(
          partial: "audits/chat_message",
          locals: { step: step, audit: @audit }
        )
        Turbo::StreamsChannel.broadcast_append_to(
          @audit,
          target: "chat-messages",
          html: html_chat_message
        )
        puts "✅ Chat message broadcast sent"
      rescue => e
        puts "⚠️ Failed to broadcast chat message: #{e.message}"
        puts e.backtrace.first(3).join("\n")
      end
      
      # Broadcast step details update (replace container with latest step)
      Turbo::StreamsChannel.broadcast_update_to(
        @audit,
        target: "step-details-container",
        html: html_step_details
      )
      puts "✅ Step details broadcast sent"
      
      # Broadcast slideshow update if step has screenshot
      if step.screenshot_base64.present?
        broadcast_slideshow_update(step)
        puts "✅ Screenshot slideshow broadcast sent"
      end
      
      log("✅ Step #{step.step_number} broadcast complete", type: :success)
    rescue => e
      log("⚠️ Failed to broadcast step update: #{e.message}", type: :warning)
      puts "⚠️ Broadcast error: #{e.message}"
      puts e.backtrace.first(3).join("\n")
      # Fallback: build HTML manually if rendering fails
      begin
      html_log_line = build_step_log_line_html(step)
      html_step_details = build_step_details_html(step)
      
      Turbo::StreamsChannel.broadcast_append_to(
        @audit,
        target: "mission_logs",
        html: html_log_line
      )
      
      # Broadcast chat message to chat
      begin
        html_chat_message = ApplicationController.render(
          partial: "audits/chat_message",
          locals: { step: step, audit: @audit }
        )
        Turbo::StreamsChannel.broadcast_append_to(
          @audit,
          target: "chat-messages",
          html: html_chat_message
        )
      rescue => e
        puts "⚠️ Fallback chat message broadcast failed: #{e.message}"
        puts e.backtrace.first(3).join("\n")
      end
      
      Turbo::StreamsChannel.broadcast_update_to(
        @audit,
        target: "step-details-container",
        html: html_step_details
      )
      rescue => e2
        log("⚠️ Fallback broadcast also failed: #{e2.message}", type: :error)
      end
    end
  end
  
  def build_step_log_line_html(step)
    thought_escaped = ERB::Util.html_escape(step.thought || "")
    tool_escaped = ERB::Util.html_escape(step.tool_used || "")
    "<div class='log-line cursor-pointer hover:bg-gray-800 p-1 rounded transition-all duration-200' onclick='showStepDetails(#{step.step_number})' data-step-number='#{step.step_number}'>
      <span class='text-gray-500 dark:text-gray-400'>Step #{step.step_number}:</span>
      <span class='text-white'>#{thought_escaped}</span>
      <span class='text-yellow-400'>[#{tool_escaped}]</span>
    </div>"
  end
  
  def build_step_details_html(step)
    thought_escaped = ERB::Util.html_escape(step.thought || "")
    tool_escaped = ERB::Util.html_escape(step.tool_used || "")
    feedback_escaped = ERB::Util.html_escape(step.feedback || "")
    
    html = "<div id='step-#{step.step_number}-details' class='step-details animate-fade-in'>"
    html += "<div class='mb-3'>"
    html += "<h4 class='font-semibold text-lg'>Step #{step.step_number}</h4>"
    html += "<p class='text-gray-700 dark:text-gray-300 mb-2'>#{thought_escaped}</p>"
    html += "<p class='text-sm text-gray-500 dark:text-gray-400'><strong>Action:</strong> #{tool_escaped}</p>"
    if step.url_before && step.url_after
      html += "<p class='text-sm text-gray-500 dark:text-gray-400'><strong>URL:</strong> #{ERB::Util.html_escape(step.url_before)} → #{ERB::Util.html_escape(step.url_after)}</p>"
    end
    html += "</div>"
    if step.screenshot_base64.present?
      html += "<div class='mb-4'><h5 class='font-semibold mb-2'>Screenshot</h5>"
      html += "<img src='data:image/png;base64,#{step.screenshot_base64}' alt='Step #{step.step_number} screenshot' class='w-full border border-gray-300 rounded shadow-sm max-h-96 object-contain bg-white transition-all duration-300 hover:shadow-md' loading='lazy'>"
      html += "</div>"
    end
    if step.feedback.present?
      feedback_lines = if step.feedback.is_a?(String)
                         step.feedback.split(';').map(&:strip).reject(&:empty?)
                       elsif step.feedback.is_a?(Array)
                         step.feedback.map(&:to_s).reject(&:empty?)
                       else
                         [step.feedback.to_s]
                       end
      
      if feedback_lines.any?
        html += "<div class='mb-3 bg-gray-50 dark:bg-gray-800 rounded-lg p-4'>"
        html += "<h5 class='font-semibold mb-2 text-gray-800 dark:text-gray-200'>Feedback</h5>"
        html += "<ul class='space-y-1'>"
        feedback_lines.each do |feedback_line|
          escaped_line = ERB::Util.html_escape(feedback_line)
          html += "<li class='text-sm text-gray-700 dark:text-gray-300'>• #{escaped_line}</li>"
        end
        html += "</ul></div>"
      else
        html += "<div class='mb-3'><h5 class='font-semibold mb-1'>Feedback</h5>"
        html += "<p class='text-sm text-gray-600 dark:text-gray-400'>#{feedback_escaped}</p></div>"
      end
    end
    html += "</div>"
    html
  end
  
  def broadcast_slideshow_update(step)
    return unless @audit && step && step.screenshot_base64.present?
    
    # The slideshow will automatically update when step-details-container is updated
    # via the turbo:after-stream-render event listener in the view
    # We just need to trigger a custom event that JavaScript can listen to
    # Use a hidden element update to trigger the event
    html = "<div data-slideshow-trigger='step-#{step.step_number}' style='display:none;' data-step-number='#{step.step_number}'></div>"
    
    Turbo::StreamsChannel.broadcast_append_to(
      @audit,
      target: "screenshot-slideshow",
      html: html
    )
    
    log("📡 Slideshow update trigger sent for step #{step.step_number}", type: :info)
  rescue => e
    log("⚠️ Failed to broadcast slideshow update: #{e.message}", type: :warning)
    puts "⚠️ Slideshow broadcast error: #{e.message}"
  end
end
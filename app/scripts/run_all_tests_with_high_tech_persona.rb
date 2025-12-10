# Run all test scenarios with the highest tech literacy persona
# Generates a comprehensive results document
# Usage: rails runner app/scripts/run_all_tests_with_high_tech_persona.rb [output_file]

require_relative "test_scenarios"
require_relative "../models/concerns/completion_statuses"
require_relative "../models/concerns/persona_constants"
require_relative "../models/concerns/test_statuses"
require_relative "../models/concerns/audit_statuses"
require "date"
require "fileutils"

include CompletionStatuses
include PersonaConstants
include TestStatuses

HIGH_TECH_PERSONA = PersonaConstants::ZOOMER_HACKER # Highest tech literacy (10/10)

def format_timestamp
  Time.current.strftime("%Y-%m-%d %H:%M:%S")
end

def run_scenario(site_key, scenario_id, persona_key)
  scenario = TestScenarios.get_scenario(site_key, scenario_id)
  return nil unless scenario

  site_data = TestScenarios::SCENARIOS[site_key]
  scenario_data = site_data[:scenarios].find { |s| s[:id] == scenario_id }

  puts "\n" + "=" * 100
  puts "🧪 TESTING: #{site_data[:name]} - #{scenario_data[:id]}"
  puts "=" * 100
  puts "Goal: #{scenario[:goal]}"
  puts "URL: #{scenario[:url]}"
  puts "Difficulty: #{scenario_data[:difficulty]}"
  puts "Persona: #{persona_key} (Tech Literacy: 10/10)"
  puts "=" * 100

  start_time = Time.current

  begin
    runner = AgentRunner.new(
      url: scenario[:url],
      goal: scenario[:goal],
      persona_key: persona_key
    )
    results = runner.run
    duration = Time.current - start_time

    {
      success: true,
      scenario: {
        site_key: site_key,
        site_name: site_data[:name],
        scenario_id: scenario_id,
        goal: scenario[:goal],
        url: scenario[:url],
        difficulty: scenario_data[:difficulty],
        notes: scenario_data[:notes]
      },
      persona: {
        name: results[:persona][:name],
        tech_literacy: results[:persona][:tech_literacy],
        patience_level: results[:persona][:patience_level]
      },
      results: results,
      duration: duration,
      error: nil
    }
  rescue => e
    duration = Time.current - start_time
    puts "\n❌ ERROR: #{e.message}"
    
    {
      success: false,
      scenario: {
        site_key: site_key,
        site_name: site_data[:name],
        scenario_id: scenario_id,
        goal: scenario[:goal],
        url: scenario[:url],
        difficulty: scenario_data[:difficulty],
        notes: scenario_data[:notes]
      },
      persona: {
        name: "Eliza (QA Engineer)",
        tech_literacy: 10,
        patience_level: 10
      },
      results: nil,
      duration: duration,
      error: {
        message: e.message,
        backtrace: e.backtrace.first(10)
      }
    }
  end
end

def determine_status(test_result)
  return TestStatuses::ERROR unless test_result[:success]
  return TestStatuses::ERROR if test_result[:error]

  final_status = test_result[:results][:final_status]
  case final_status[:status]
  when CompletionStatuses::COMPLETED, CompletionStatuses::LIKELY_COMPLETED
    TestStatuses::PASSED
  when AuditStatuses::FAILED
    TestStatuses::FAILED
  else
    "UNKNOWN"
  end
end

def format_markdown(test_results)
  output = []
  
  # Header
  output << "# Test Results: Highest Tech Literacy Persona"
  output << ""
  output << "**Generated:** #{format_timestamp}"
  output << "**Persona:** Eliza (QA Engineer) - Tech Literacy: 10/10, Patience: 10/10"
  output << ""
  output << "---"
  output << ""

  # Summary
  total_tests = test_results.length
  passed = test_results.count { |r| determine_status(r) == TestStatuses::PASSED }
  failed = test_results.count { |r| determine_status(r) == TestStatuses::FAILED }
  errors = test_results.count { |r| determine_status(r) == TestStatuses::ERROR }
  pass_rate = total_tests > 0 ? (passed.to_f / total_tests * 100).round(1) : 0

  output << "## Summary"
  output << ""
  output << "| Metric | Count |"
  output << "|--------|-------|"
  output << "| **Total Tests** | #{total_tests} |"
  output << "| **Passed** | #{passed} |"
  output << "| **Failed** | #{failed} |"
  output << "| **Errors** | #{errors} |"
  output << "| **Pass Rate** | #{pass_rate}% |"
  output << ""
  output << "---"
  output << ""

  # Detailed Results
  output << "## Detailed Test Results"
  output << ""

  test_results.each_with_index do |test_result, index|
    status = determine_status(test_result)
    status_emoji = case status
                   when TestStatuses::PASSED then "✅"
                   when TestStatuses::FAILED then "❌"
                   when TestStatuses::ERROR then "⚠️"
                   else "❓"
                   end

    scenario = test_result[:scenario]
    
    output << "### Test #{index + 1}: #{scenario[:site_name]} - #{scenario[:scenario_id]}"
    output << ""
    output << "**Status:** #{status_emoji} #{status}"
    output << ""
    output << "| Field | Value |"
    output << "|-------|-------|"
    output << "| **Site** | #{scenario[:site_name]} |"
    output << "| **Scenario ID** | `#{scenario[:scenario_id]}` |"
    output << "| **Goal** | #{scenario[:goal]} |"
    output << "| **URL** | #{scenario[:url]} |"
    output << "| **Difficulty** | #{scenario[:difficulty]} |"
    output << "| **Duration** | #{test_result[:duration].round(2)}s |"
    output << ""

    if scenario[:notes]
      output << "**Notes:** #{scenario[:notes]}"
      output << ""
    end

    # Error details
    if test_result[:error]
      output << "#### Error Details"
      output << ""
      output << "```"
      output << test_result[:error][:message]
      output << ""
      output << "Backtrace:"
      test_result[:error][:backtrace].each do |line|
        output << line
      end
      output << "```"
      output << ""
    end

    # Results details
    if test_result[:results]
      results = test_result[:results]
      
      output << "#### Final Status"
      output << ""
      final_status = results[:final_status]
      output << "- **Status:** #{final_status[:status]}"
      output << "- **Reason:** #{final_status[:reason]}"
      if final_status[:ux_feedback]
        output << "- **UX Feedback:** #{final_status[:ux_feedback]}"
      end
      output << ""

      output << "#### Statistics"
      output << ""
      output << "- **Total Steps:** #{results[:total_steps]}"
      output << "- **Execution Time:** #{test_result[:duration].round(2)}s"
      output << ""

      # Steps
      if results[:steps] && results[:steps].any?
        output << "#### Steps Taken"
        output << ""
        
        results[:steps].each_with_index do |step, step_index|
          output << "**Step #{step_index + 1}:**"
          output << ""
          output << "**Thought:** #{step[:thought]}"
          output << ""
          output << "**Action:** `#{step[:tool]}`"
          
          if step[:selector]
            output << ""
            output << "**Target:** `#{step[:selector]}`"
          end
          
          if step[:text_typed]
            output << ""
            output << "**Text Typed:** `#{step[:text_typed]}`"
          end
          
          if step[:url_before] && step[:url_after]
            output << ""
            output << "**URL Change:** `#{step[:url_before]}` → `#{step[:url_after]}`"
          end
          
          if step[:feedback] && step[:feedback].any?
            output << ""
            output << "**Feedback:**"
            step[:feedback].each do |fb|
              output << "- #{fb}"
            end
          end
          
          if step[:error]
            output << ""
            output << "**Error:** `#{step[:error]}`"
          end
          
          output << ""
          output << "---"
          output << ""
        end
      end

      # Thought History
      if results[:thought_history] && results[:thought_history].any?
        output << "#### Thought History"
        output << ""
        results[:thought_history].each_with_index do |thought, thought_index|
          output << "#{thought_index + 1}. #{thought}"
          output << ""
        end
      end
    end

    output << ""
    output << "---"
    output << ""
  end

  # Footer
  output << ""
  output << "---"
  output << ""
  output << "*Report generated automatically by the test runner*"
  output << ""

  output.join("\n")
end

def collect_all_scenarios
  all_scenarios = []
  
  TestScenarios::SCENARIOS.each do |site_key, site_data|
    site_data[:scenarios].each do |scenario|
      all_scenarios << {
        site_key: site_key,
        scenario_id: scenario[:id]
      }
    end
  end

  all_scenarios
end

# Main execution
puts "\n" + "=" * 100
puts "🚀 RUNNING ALL TEST SCENARIOS WITH HIGHEST TECH LITERACY PERSONA"
puts "=" * 100
puts "Persona: #{HIGH_TECH_PERSONA} (Eliza - QA Engineer)"
puts "Tech Literacy: 10/10"
puts "Patience: 10/10"
puts "=" * 100

all_scenarios = collect_all_scenarios
puts "\n📋 Found #{all_scenarios.length} test scenarios to run"
puts ""

# Run all scenarios
test_results = []
all_scenarios.each_with_index do |scenario_info, index|
  puts "\n[#{index + 1}/#{all_scenarios.length}] Running scenario..."
  
  result = run_scenario(
    scenario_info[:site_key],
    scenario_info[:scenario_id],
    HIGH_TECH_PERSONA
  )
  
  test_results << result if result
  
  # Small delay between tests to avoid rate limiting
  sleep(1) if index < all_scenarios.length - 1
end

# Generate markdown document
output_filename = ARGV[0] || "test_results_#{Time.current.strftime('%Y%m%d_%H%M%S')}.md"
output_path = Rails.root.join("docs", "test_results", output_filename)

# Create directory if it doesn't exist
FileUtils.mkdir_p(File.dirname(output_path))

markdown_content = format_markdown(test_results)
File.write(output_path, markdown_content)

puts "\n" + "=" * 100
puts "✅ TEST RUN COMPLETE"
puts "=" * 100
puts ""
puts "Results saved to: #{output_path}"
puts ""

# Print summary
total = test_results.length
passed = test_results.count { |r| determine_status(r) == TestStatuses::PASSED }
failed = test_results.count { |r| determine_status(r) == TestStatuses::FAILED }
errors = test_results.count { |r| determine_status(r) == TestStatuses::ERROR }

puts "Summary:"
puts "  Total: #{total}"
puts "  ✅ Passed: #{passed}"
puts "  ❌ Failed: #{failed}"
puts "  ⚠️  Errors: #{errors}"
puts ""



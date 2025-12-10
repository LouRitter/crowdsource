# Run a specific test scenario
# Usage: rails runner app/scripts/run_test_scenario.rb [site_key] [scenario_id] [persona]
#
# Examples:
#   rails runner app/scripts/run_test_scenario.rb books_toscrape find_and_add_book boomer
#   rails runner app/scripts/run_test_scenario.rb the_internet login_success hacker
#   rails runner app/scripts/run_test_scenario.rb books_toscrape find_and_add_book

require_relative "test_scenarios"
require_relative "../models/concerns/completion_statuses"
require_relative "../models/concerns/persona_constants"

include CompletionStatuses
include PersonaConstants

def display_results(results, scenario_name)
  puts "\n" + "=" * 80
  puts "📊 RESULTS: #{scenario_name}"
  puts "=" * 80

  puts "\n👤 PERSONA INFO:"
  puts "  Name: #{results[:persona][:name]}"
  puts "  Tech Literacy: #{results[:persona][:tech_literacy]}/10"
  puts "  Patience Level: #{results[:persona][:patience_level]}/10"

  puts "\n🎯 TASK:"
  puts "  Goal: #{results[:goal]}"
  puts "  Starting URL: #{results[:url]}"

  puts "\n📈 FINAL STATUS:"
  status_emoji = CompletionStatuses.completed?(results[:final_status][:status]) ? "✅" : "❌"
  puts "  #{status_emoji} #{results[:final_status][:status].upcase}: #{results[:final_status][:reason]}"
  if results[:final_status][:ux_feedback]
    puts "  💡 UX Feedback: #{results[:final_status][:ux_feedback]}"
  end
  puts "  Total Steps: #{results[:total_steps]}"

  puts "\n🧠 THOUGHT PROCESS & ACTIONS:"
  puts "-" * 80
  results[:steps].each_with_index do |step, index|
    puts "\n  STEP #{index + 1}:"
    puts "    🤔 Thought: #{step[:thought]}"
    puts "    👉 Action: #{step[:tool]}"
    if step[:selector]
      puts "    🎯 Target: #{step[:selector]}"
    end
    if step[:text_typed]
      puts "    ⌨️  Typed: #{step[:text_typed]}"
    end
    if step[:url_before] && step[:url_after]
      puts "    📍 URL: #{step[:url_before]} → #{step[:url_after]}"
    end
    unless step[:feedback].empty?
      step[:feedback].each do |fb|
        puts "    💬 Feedback: #{fb}"
      end
    end
    if step[:error]
      puts "    ⚠️  Error: #{step[:error]}"
    end
  end

  puts "\n" + "=" * 80
end

# Parse arguments
if ARGV.empty? || ARGV[0] == "list"
  TestScenarios.list_all_scenarios
  exit 0
end

site_key = ARGV[0]&.to_sym
scenario_id = ARGV[1]
persona_key = (ARGV[2]&.to_sym || PersonaConstants::DEFAULT_PERSONA)

if site_key.nil? || scenario_id.nil?
  puts "Usage: rails runner app/scripts/run_test_scenario.rb [site_key] [scenario_id] [persona]"
  puts "\nTo see all available scenarios:"
  puts "  rails runner app/scripts/run_test_scenario.rb list"
  exit 1
end

scenario = TestScenarios.get_scenario(site_key, scenario_id)

unless scenario
  puts "❌ Scenario not found: #{site_key} / #{scenario_id}"
  puts "\nAvailable scenarios for #{site_key}:"
  site_data = TestScenarios::SCENARIOS[site_key]
  if site_data
    site_data[:scenarios].each do |s|
      puts "  - #{s[:id]}: #{s[:goal]}"
    end
  else
    puts "  Site '#{site_key}' not found."
    puts "\nAvailable sites:"
    TestScenarios::SCENARIOS.keys.each { |k| puts "  - #{k}" }
  end
  exit 1
end

puts "\n" + "=" * 80
puts "🧪 RUNNING TEST SCENARIO"
puts "=" * 80
puts "Site: #{TestScenarios::SCENARIOS[site_key][:name]}"
puts "Scenario: #{scenario[:name]}"
puts "Difficulty: #{scenario[:difficulty]}"
puts "Persona: #{persona_key}"
puts "Goal: #{scenario[:goal]}"
puts "URL: #{scenario[:url]}"
puts "=" * 80

begin
  runner = AgentRunner.new(
    url: scenario[:url],
    goal: scenario[:goal],
    persona_key: persona_key
  )
  results = runner.run
  display_results(results, scenario[:name])
rescue => e
  puts "\n❌ ERROR: #{e.message}"
  puts e.backtrace.first(10).join("\n")
  exit 1
end


# Run this from your terminal with:
# rails runner app/scripts/run_personas.rb [boomer|hacker|both]
#
# Examples:
#   rails runner app/scripts/run_personas.rb boomer    # Run only Boomer persona
#   rails runner app/scripts/run_personas.rb hacker    # Run only Hacker persona
#   rails runner app/scripts/run_personas.rb both       # Run both (default)
#   rails runner app/scripts/run_personas.rb            # Run both (default)

require "json"
require_relative "../models/concerns/completion_statuses"
require_relative "../models/concerns/persona_constants"

include CompletionStatuses
include PersonaConstants

def display_results(results, persona_name)
  puts "\n\n" + "═" * 80
  puts "📊 SUMMARY: #{persona_name}"
  puts "═" * 80

  status_emoji = CompletionStatuses.completed?(results[:final_status][:status]) ? "✅" : "❌"
  puts "\n#{status_emoji} Final Status: #{results[:final_status][:status].upcase}"
  puts "   Reason: #{results[:final_status][:reason]}"
  
  if results[:final_status][:ux_feedback]
    puts "\n💡 UX Feedback:"
    puts "   #{results[:final_status][:ux_feedback]}"
  end
  
  puts "\n📊 Statistics:"
  puts "   Total Steps: #{results[:total_steps]}"
  puts "   Total Thoughts: #{results[:thought_history].length}"
  puts "   Tech Literacy: #{results[:persona][:tech_literacy]}/10"
  puts "   Patience Level: #{results[:persona][:patience_level]}/10"

  puts "\n" + "═" * 80
end

def run_boomer_persona(goal)
  puts "\n" + "=" * 80
  puts "🧪 EXPERIMENT: THE BOOMER"
  puts "=" * 80
  puts "Target: Books to Scrape (Sandbox Bookstore)"
  puts "Persona: Boomer (Low Tech Literacy)"
  puts "Goal: #{goal}"
  puts "-" * 80
  puts "\n🎬 Starting agent execution...\n\n"

  begin
    runner = AgentRunner.new(
      url: "http://books.toscrape.com",
      goal: goal,
      persona_key: PersonaConstants::BOOMER
    )
    results = runner.run
    display_results(results, "BOOMER")
    results
  rescue => e
    puts "\n❌ Boomer Agent Crashed: #{e.message}"
    puts e.backtrace.first(5).join("\n")
    nil
  end
end

def run_hacker_persona(goal)
  puts "\n" + "=" * 80
  puts "🧪 EXPERIMENT: THE HACKER"
  puts "=" * 80
  puts "Target: Books to Scrape (Sandbox Bookstore)"
  puts "Persona: Eliza (QA Engineer)"
  puts "Goal: #{goal}"
  puts "-" * 80
  puts "\n🎬 Starting agent execution...\n\n"

  begin
    runner = AgentRunner.new(
      url: "http://books.toscrape.com",
      goal: goal,
      persona_key: PersonaConstants::ZOOMER_HACKER
    )
    results = runner.run
    display_results(results, "HACKER")
    results
  rescue => e
    puts "\n❌ Hacker Agent Crashed: #{e.message}"
    puts e.backtrace.first(5).join("\n")
    nil
  end
end

book_title = "Judo: Seven Steps to Black Belt (an Introductory Guide for Beginners)"
goal = "Find the book 'Judo: Seven Steps to Black Belt (an Introductory Guide for Beginners)' and add it to the basket"

mode = ARGV[0]&.downcase || "both"

boomer_results = nil
hacker_results = nil

case mode
when "boomer"
  boomer_results = run_boomer_persona(goal)
when "hacker"
  hacker_results = run_hacker_persona(goal)
when "both"
  boomer_results = run_boomer_persona(goal)
  
  puts "\n\nWaiting 5 seconds to avoid rate limits..."
  sleep(5)
  
  hacker_results = run_hacker_persona(goal)
  
  puts "\n\n" + "═" * 80
  puts "🔬 COMPARISON SUMMARY"
  puts "═" * 80
  
  if boomer_results && hacker_results
    boomer_status_emoji = CompletionStatuses.completed?(boomer_results[:final_status][:status]) ? "✅" : "❌"
    hacker_status_emoji = CompletionStatuses.completed?(hacker_results[:final_status][:status]) ? "✅" : "❌"
    
    puts "\n👴 BOOMER:"
    puts "   #{boomer_status_emoji} Status: #{boomer_results[:final_status][:status]}"
    puts "   Steps: #{boomer_results[:total_steps]}"
    puts "   Thoughts: #{boomer_results[:thought_history].length}"
    
    puts "\n🧑‍💻 HACKER:"
    puts "   #{hacker_status_emoji} Status: #{hacker_results[:final_status][:status]}"
    puts "   Steps: #{hacker_results[:total_steps]}"
    puts "   Thoughts: #{hacker_results[:thought_history].length}"
    
    puts "\n📈 INSIGHTS:"
    if boomer_results[:total_steps] > hacker_results[:total_steps]
      puts "   Boomer took #{boomer_results[:total_steps] - hacker_results[:total_steps]} more steps than Hacker"
    elsif hacker_results[:total_steps] > boomer_results[:total_steps]
      puts "   Hacker took #{hacker_results[:total_steps] - boomer_results[:total_steps]} more steps than Boomer"
    else
      puts "   Both personas took the same number of steps"
    end
    
    if CompletionStatuses.completed?(boomer_results[:final_status][:status]) && !CompletionStatuses.completed?(hacker_results[:final_status][:status])
      puts "   ⚠️ Boomer succeeded but Hacker failed - interesting!"
    elsif CompletionStatuses.completed?(hacker_results[:final_status][:status]) && !CompletionStatuses.completed?(boomer_results[:final_status][:status])
      puts "   ⚠️ Hacker succeeded but Boomer failed - possible UX issue for less tech-savvy users"
    elsif !CompletionStatuses.completed?(boomer_results[:final_status][:status]) && !CompletionStatuses.completed?(hacker_results[:final_status][:status])
      puts "   ⚠️ Both personas failed - critical UX or functionality issue"
    else
      puts "   ✓ Both personas succeeded"
    end
  end
  
  puts "\n" + "═" * 80
else
  puts "⚠️ Unknown mode: #{mode}"
  puts "Usage: rails runner app/scripts/run_personas.rb [boomer|hacker|both]"
  exit 1
end
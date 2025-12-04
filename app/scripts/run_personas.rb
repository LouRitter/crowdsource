# Run this from your terminal with:
# rails runner app/scripts/run_personas.rb [boomer|hacker|both]
#
# Examples:
#   rails runner app/scripts/run_personas.rb boomer    # Run only Boomer persona
#   rails runner app/scripts/run_personas.rb hacker    # Run only Hacker persona
#   rails runner app/scripts/run_personas.rb both       # Run both (default)
#   rails runner app/scripts/run_personas.rb            # Run both (default)

require "json"

def display_results(results, persona_name)
  puts "\n" + "=" * 80
  puts "📊 RESULTS: #{persona_name}"
  puts "=" * 80

  puts "\n👤 PERSONA INFO:"
  puts "  Name: #{results[:persona][:name]}"
  puts "  Tech Literacy: #{results[:persona][:tech_literacy]}/10"
  puts "  Patience Level: #{results[:persona][:patience_level]}/10"

  puts "\n🎯 TASK:"
  puts "  Goal: #{results[:goal]}"
  puts "  Starting URL: #{results[:url]}"

  puts "\n📈 FINAL STATUS:"
  status_emoji = results[:final_status][:status] == "success" ? "✅" : "❌"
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

  puts "\n📝 COMPLETE THOUGHT HISTORY:"
  puts "-" * 80
  results[:thought_history].each_with_index do |thought, index|
    puts "  #{index + 1}. #{thought}"
  end

  puts "\n" + "=" * 80
end

def run_boomer_persona(goal)
  puts "\n===== 🧪 EXPERIMENT: THE BOOMER ====="
  puts "Target: Books to Scrape (Sandbox Bookstore)"
  puts "Persona: Boomer (Low Tech Literacy)"
  puts "Goal: #{goal}"
  puts "-----------------------------------------"

  begin
    runner = AgentRunner.new(
      url: "http://books.toscrape.com",
      goal: goal,
      persona_key: :boomer
    )
    results = runner.run
    display_results(results, "BOOMER")
    results
  rescue => e
    puts "⚠️ Boomer Agent Crashed: #{e.message}"
    puts e.backtrace.first(5).join("\n")
    nil
  end
end

def run_hacker_persona(goal)
  puts "\n===== 🧪 EXPERIMENT: THE HACKER ====="
  puts "Target: Books to Scrape (Sandbox Bookstore)"
  puts "Persona: Eliza (QA Engineer)"
  puts "Goal: #{goal}"
  puts "-----------------------------------------"

  begin
    runner = AgentRunner.new(
      url: "http://books.toscrape.com",
      goal: goal,
      persona_key: :zoomer_hacker
    )
    results = runner.run
    display_results(results, "HACKER")
    results
  rescue => e
    puts "⚠️ Hacker Agent Crashed: #{e.message}"
    puts e.backtrace.first(5).join("\n")
    nil
  end
end

book_title = "Judo: Seven Steps to Black Belt (an Introductory Guide for Beginners)"
goal = "Find the book '#{book_title}' and add it to the basket"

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
  
  puts "\n\n📊 COMPARISON SUMMARY"
  puts "=" * 80
  if boomer_results && hacker_results
    puts "Boomer: #{boomer_results[:final_status][:status]} (#{boomer_results[:total_steps]} steps)"
    puts "Hacker: #{hacker_results[:final_status][:status]} (#{hacker_results[:total_steps]} steps)"
    puts "\nBoomer Thoughts: #{boomer_results[:thought_history].length}"
    puts "Hacker Thoughts: #{hacker_results[:thought_history].length}"
  end
else
  puts "⚠️ Unknown mode: #{mode}"
  puts "Usage: rails runner app/scripts/run_personas.rb [boomer|hacker|both]"
  exit 1
end
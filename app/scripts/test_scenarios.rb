# Test Scenarios for Web Agent Testing
# These scenarios use bot-friendly test sites that won't flag automation

module TestScenarios
  SCENARIOS = {
  # Books to Scrape - E-commerce testing
  books_toscrape: {
    name: "Books to Scrape - E-commerce",
    url: "http://books.toscrape.com",
    description: "Sandbox bookstore with pagination, product details, and cart functionality",
    scenarios: [
      {
        id: "find_and_add_book",
        goal: "Find the book 'Judo: Seven Steps to Black Belt (an Introductory Guide for Beginners)' and add it to the basket",
        difficulty: "medium",
        notes: "Requires pagination (book is on page 5), finding correct item, and adding to cart"
      },
      {
        id: "navigate_category",
        goal: "Navigate to the 'Travel' category and browse the books",
        difficulty: "easy",
        notes: "Tests basic navigation and category selection"
      },
      {
        id: "find_expensive_book",
        goal: "Find the most expensive book on the site and view its details",
        difficulty: "hard",
        notes: "Requires comparing prices across multiple pages"
      }
    ]
  },

  # The Internet - Comprehensive UI testing
  the_internet: {
    name: "The Internet - UI Elements",
    url: "https://the-internet.herokuapp.com",
    description: "Test site with various UI patterns and challenges",
    scenarios: [
      {
        id: "login_success",
        goal: "Log in with username 'tomsmith' and password 'SuperSecretPassword!'",
        difficulty: "easy",
        notes: "Tests form filling and submission. Go to /login first."
      },
      {
        id: "checkboxes",
        goal: "Go to the checkboxes page and check all checkboxes",
        difficulty: "easy",
        notes: "Tests checkbox interaction. Navigate to /checkboxes first."
      },
      {
        id: "dropdown_select",
        goal: "Go to the dropdown page and select 'Option 2'",
        difficulty: "easy",
        notes: "Tests dropdown selection. Navigate to /dropdown first."
      },
      {
        id: "dynamic_loading",
        goal: "Go to dynamic loading, click start, and wait for 'Hello World!' to appear",
        difficulty: "medium",
        notes: "Tests waiting for dynamic content. Navigate to /dynamic_loading/1 first."
      },
      {
        id: "file_upload",
        goal: "Go to file upload page and upload a file (any file)",
        difficulty: "medium",
        notes: "Tests file upload functionality. Navigate to /upload first."
      }
    ]
  },

  # Example Domain - Simple navigation
  example_domain: {
    name: "Example Domain",
    url: "https://example.com",
    description: "Simple test page for basic navigation",
    scenarios: [
      {
        id: "read_page",
        goal: "Read the page and identify what information is displayed",
        difficulty: "easy",
        notes: "Tests basic page reading and content understanding"
      }
    ]
  },

  # HTML5 Test Pages - Form testing
  html5_test: {
    name: "HTML5 Test Pages",
    url: "https://www.html5test.com",
    description: "Browser compatibility testing site",
    scenarios: [
      {
        id: "navigate_features",
        goal: "Navigate through the site and find information about WebGL support",
        difficulty: "medium",
        notes: "Tests navigation and information finding on a real-world site"
      }
    ]
  },

  # Wikipedia - Information finding
  wikipedia: {
    name: "Wikipedia",
    url: "https://en.wikipedia.org",
    description: "Real-world site with complex navigation",
    scenarios: [
      {
        id: "search_article",
        goal: "Search for 'Ruby programming language' and read the first paragraph of the article",
        difficulty: "medium",
        notes: "Tests search functionality and content reading. Wikipedia is generally bot-friendly for read operations."
      },
      {
        id: "navigate_categories",
        goal: "Find the 'Computer programming' category page",
        difficulty: "easy",
        notes: "Tests navigation through category links"
      }
    ]
  },

  # MDN Web Docs - Documentation navigation
  mdn: {
    name: "MDN Web Docs",
    url: "https://developer.mozilla.org",
    description: "Web documentation site",
    scenarios: [
      {
        id: "find_documentation",
        goal: "Find documentation for JavaScript 'Array.map' method",
        difficulty: "medium",
        notes: "Tests search and documentation navigation"
      }
    ]
  }
  }.freeze

  def self.list_all_scenarios
  puts "\n" + "=" * 80
  puts "AVAILABLE TEST SCENARIOS"
  puts "=" * 80
  
    SCENARIOS.each do |site_key, site_data|
    puts "\n📍 #{site_data[:name]}"
    puts "   URL: #{site_data[:url]}"
    puts "   Description: #{site_data[:description]}"
    puts "   Scenarios:"
    
    site_data[:scenarios].each do |scenario|
      difficulty_emoji = case scenario[:difficulty]
                        when "easy" then "🟢"
                        when "medium" then "🟡"
                        when "hard" then "🔴"
                        else "⚪"
                        end
      
      puts "     #{difficulty_emoji} [#{scenario[:id]}] #{scenario[:goal]}"
      puts "        Notes: #{scenario[:notes]}"
    end
  end
  
  puts "\n" + "=" * 80
end

  def self.get_scenario(site_key, scenario_id)
    site_data = SCENARIOS[site_key.to_sym]
    return nil unless site_data
    
    scenario = site_data[:scenarios].find { |s| s[:id] == scenario_id.to_s }
    return nil unless scenario
    
    {
      url: site_data[:url],
      goal: scenario[:goal],
      name: "#{site_data[:name]} - #{scenario[:id]}",
      difficulty: scenario[:difficulty],
      notes: scenario[:notes]
    }
  end
end

# Example usage:
# ruby -e "load 'app/scripts/test_scenarios.rb'; TestScenarios.list_all_scenarios"
# ruby -e "load 'app/scripts/test_scenarios.rb'; puts TestScenarios.get_scenario(:books_toscrape, 'find_and_add_book').inspect"


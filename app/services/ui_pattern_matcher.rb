# UI Pattern Matcher
# Recognizes common UI patterns and provides hints for interaction strategies

class UiPatternMatcher
  PATTERNS = {
    search: {
      indicators: [
        { selector: '[class*="search"]', weight: 3 },
        { selector: '[id*="search"]', weight: 3 },
        { selector: 'input[type="search"]', weight: 5 },
        { selector: 'input[placeholder*="Search"]', weight: 5 },
        { selector: 'button[title*="Search"]', weight: 4 },
        { selector: '[data-glean-id*="search"]', weight: 4 },
        { selector: '[role="searchbox"]', weight: 5 },
        { selector: 'mdn-search-button', weight: 4 },
        { aria_label: /search/i, weight: 3 }
      ],
      interaction_strategies: [:shadow_dom, :keyboard_shortcuts, :focus_reveal],
      likely_hidden: true
    },
    
    dropdown_menu: {
      indicators: [
        { selector: '[class*="dropdown"]', weight: 3 },
        { selector: '[class*="menu"]', weight: 2 },
        { selector: '[role="menu"]', weight: 5 },
        { selector: '[role="listbox"]', weight: 5 },
        { selector: 'select', weight: 5 },
        { selector: '[aria-haspopup="true"]', weight: 4 },
        { selector: '[aria-expanded]', weight: 4 }
      ],
      interaction_strategies: [:hover_reveal, :focus_reveal],
      likely_hidden: true
    },
    
    navigation: {
      indicators: [
        { selector: 'nav', weight: 5 },
        { selector: '[role="navigation"]', weight: 5 },
        { selector: '[class*="nav"]', weight: 3 },
        { selector: '[class*="menu"]', weight: 2 }
      ],
      interaction_strategies: [:hover_reveal],
      likely_hidden: false
    },
    
    modal_dialog: {
      indicators: [
        { selector: '[role="dialog"]', weight: 5 },
        { selector: '[class*="modal"]', weight: 3 },
        { selector: '[class*="overlay"]', weight: 2 },
        { selector: '[aria-modal="true"]', weight: 5 }
      ],
      interaction_strategies: [:keyboard_shortcuts],
      likely_hidden: true
    },
    
    accordion: {
      indicators: [
        { selector: '[aria-expanded]', weight: 4 },
        { selector: '[class*="accordion"]', weight: 3 },
        { selector: '[class*="collapse"]', weight: 2 }
      ],
      interaction_strategies: [:click_reveal],
      likely_hidden: true
    },
    
    autocomplete: {
      indicators: [
        { selector: '[class*="autocomplete"]', weight: 4 },
        { selector: '[class*="suggestions"]', weight: 3 },
        { selector: '[role="combobox"]', weight: 5 },
        { selector: '[aria-autocomplete]', weight: 5 }
      ],
      interaction_strategies: [:focus_reveal],
      likely_hidden: true
    }
  }.freeze

  def self.match_pattern(element_attributes, use_ml: true)
    # element_attributes: { tag:, class:, id:, role:, aria_label:, selector:, etc. }
    rule_based_matches = match_pattern_rule_based(element_attributes)
    
    # If ML is enabled, enhance with ML classifications
    if use_ml
      enhanced_matches = enhance_with_ml(element_attributes, rule_based_matches)
      enhanced_matches.sort_by { |m| -m[:confidence] }
    else
      rule_based_matches.sort_by { |m| -m[:confidence] }
    end
  end

  def self.match_pattern_rule_based(element_attributes)
    matches = []
    
    PATTERNS.each do |pattern_name, pattern_config|
      score = 0
      
      pattern_config[:indicators].each do |indicator|
        if indicator[:selector]
          # Check if selector matches
          if element_attributes[:selector]&.match?(/#{indicator[:selector]}/i) ||
             element_attributes[:class]&.match?(/#{indicator[:selector].gsub(/[\[\]\.]/, '')}/i)
            score += indicator[:weight]
          end
        elsif indicator[:aria_label]
          if element_attributes[:aria_label]&.match?(indicator[:aria_label])
            score += indicator[:weight]
          end
        end
      end
      
      if score > 0
        matches << {
          pattern: pattern_name,
          confidence: [score / 10.0, 1.0].min, # Normalize to 0-1
          interaction_strategies: pattern_config[:interaction_strategies],
          likely_hidden: pattern_config[:likely_hidden],
          method: 'rule_based'
        }
      end
    end
    
    matches
  end

  def self.enhance_with_ml(element_attributes, rule_based_matches)
    begin
      # Get ML classification
      ml_classification = UiComponentClassification.classify(element_attributes)
      ml_type = ml_classification[:component_type].to_sym
      ml_confidence = ml_classification[:confidence]
      
      # Get similar patterns from ML embeddings
      ml_service = MLPatternService.new
      similar_patterns = ml_service.find_similar_patterns(element_attributes, limit: 3, threshold: 0.7)
      
      enhanced = rule_based_matches.dup
      
      # Check if ML classification matches any rule-based pattern
      matching_rule = rule_based_matches.find { |m| m[:pattern] == ml_type }
      
      if matching_rule
        # Boost confidence if ML and rules agree
        matching_rule[:confidence] = [
          (matching_rule[:confidence] + ml_confidence) / 2.0 + 0.1,
          1.0
        ].min
        matching_rule[:ml_enhanced] = true
        matching_rule[:ml_confidence] = ml_confidence
      elsif ml_confidence > 0.7
        # Add ML-only pattern if high confidence and not in rules
        pattern_config = PATTERNS[ml_type]
        if pattern_config
          enhanced << {
            pattern: ml_type,
            confidence: ml_confidence,
            interaction_strategies: pattern_config[:interaction_strategies],
            likely_hidden: pattern_config[:likely_hidden],
            method: 'ml_only',
            ml_confidence: ml_confidence
          }
        end
      end
      
      # Add similar patterns from embeddings if they're new
      similar_patterns.each do |similar|
        pattern_type = similar[:pattern_type]&.to_sym
        next unless pattern_type && PATTERNS[pattern_type]
        next if enhanced.any? { |m| m[:pattern] == pattern_type }
        
        pattern_config = PATTERNS[pattern_type]
        enhanced << {
          pattern: pattern_type,
          confidence: similar[:confidence],
          interaction_strategies: pattern_config[:interaction_strategies],
          likely_hidden: pattern_config[:likely_hidden],
          method: 'embedding_similarity',
          ml_confidence: similar[:confidence]
        }
      end
      
      enhanced
    rescue => e
      Rails.logger.warn("ML enhancement failed: #{e.message}")
      rule_based_matches
    end
  end

  def self.suggest_discovery_strategy(element_attributes, use_ml: true)
    matches = match_pattern(element_attributes, use_ml: use_ml)
    
    return [] if matches.empty?
    
    # Get unique interaction strategies from all matches
    strategies = matches.flat_map { |m| m[:interaction_strategies] }.uniq
    
    # Prioritize strategies based on confidence and if element is likely hidden
    top_match = matches.first
    if top_match[:likely_hidden] && top_match[:confidence] > 0.7
      strategies
    else
      strategies
    end
  end
end


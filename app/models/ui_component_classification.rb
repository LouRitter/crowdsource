# UI Component Classification Model
# Classifies UI elements into component types using ML

class UiComponentClassification
  COMPONENT_TYPES = [
    'search',
    'dropdown',
    'navigation',
    'modal',
    'accordion',
    'autocomplete',
    'button',
    'link',
    'form_input',
    'form',
    'pagination',
    'tab',
    'tooltip',
    'other'
  ].freeze

  def self.classify(element_attributes, ml_service: nil)
    ml_service ||= MLPatternService.new
    
    # First try ML classification
    ml_classification = ml_service.classify_pattern_type(element_attributes)
    
    # Also check rule-based patterns for validation
    rule_based = UiPatternMatcher.match_pattern(element_attributes)
    
    # Combine ML and rule-based for confidence
    confidence = calculate_confidence(ml_classification, rule_based)
    
    {
      component_type: ml_classification,
      confidence: confidence,
      ml_confidence: 0.8, # ML classification confidence
      rule_based_matches: rule_based.map { |m| m[:pattern] },
      metadata: {
        element_attrs: element_attributes,
        classified_at: Time.current
      }
    }
  end

  def self.calculate_confidence(ml_type, rule_based_matches)
    base_confidence = 0.7
    
    # Boost confidence if rule-based matches support ML classification
    matching_rules = rule_based_matches.select { |m| m[:pattern].to_s == ml_type }
    
    if matching_rules.any?
      base_confidence = [base_confidence + 0.2, 1.0].min
    end
    
    # Boost if multiple rules match
    if rule_based_matches.length > 1
      base_confidence = [base_confidence + 0.1, 1.0].min
    end
    
    base_confidence
  end
end



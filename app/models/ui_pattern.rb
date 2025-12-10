class UiPattern < ApplicationRecord
  has_many :pattern_sources, dependent: :destroy

  validates :name, presence: true
  validates :category, presence: true
  validates :structure_markers, presence: true
  validates :literacy_cues, presence: true
  validates :detection_rules, presence: true

  def explicit_cues
    literacy_cues["explicit"] || []
  end

  def implicit_cues
    literacy_cues["implicit"] || []
  end

  def tags
    structure_markers["tags"] || []
  end

  def roles
    structure_markers["roles"] || []
  end

  def classes
    structure_markers["classes"] || []
  end

  def match_score(element_attributes)
    score = 0.0
    checks = 0

    if tags.present?
      checks += 1
      score += 1.0 if tags.include?(element_attributes[:tag])
    end

    if roles.present?
      checks += 1
      score += 1.0 if roles.include?(element_attributes[:role])
    end

    if classes.present?
      checks += 1
      element_classes = element_attributes[:classes] || []
      class_matches = classes.any? { |pc| element_classes.any? { |ec| ec.include?(pc) || pc.include?(ec) } }
      score += 1.0 if class_matches
    end

    if explicit_cues.present?
      checks += 1
      text = element_attributes[:text] || ""
      aria_label = element_attributes[:aria_label] || ""
      text_match = explicit_cues.any? { |cue| text.downcase.include?(cue.downcase) }
      label_match = explicit_cues.any? { |cue| aria_label.downcase.include?(cue.downcase) }
      score += 1.0 if text_match || label_match
    end

    if implicit_cues.present?
      checks += 1
      text = element_attributes[:text] || ""
      element_classes = element_attributes[:classes] || []
      text_match = implicit_cues.any? { |cue| text.include?(cue) }
      class_match = implicit_cues.any? { |cue| element_classes.any? { |ec| ec.include?(cue) } }
      score += 1.0 if text_match || class_match
    end

    return 0.0 if checks.zero?
    score / checks
  end
end


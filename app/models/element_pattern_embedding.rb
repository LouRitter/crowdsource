# Element Pattern Embedding Model
# Stores embeddings for UI element patterns for ML similarity matching

class ElementPatternEmbedding < ApplicationRecord
  validates :pattern_type, presence: true
  validates :element_attributes, presence: true
  validates :embedding_vector, presence: true

  # Scope to find patterns by type
  scope :by_type, ->(type) { where(pattern_type: type) }
  
  # Scope to find high-confidence patterns
  scope :high_confidence, -> { where('confidence >= ?', 0.7) }

  # Get embedding vector as array
  def embedding_array
    embedding_vector.is_a?(Array) ? embedding_vector : JSON.parse(embedding_vector.to_json)
  end
end



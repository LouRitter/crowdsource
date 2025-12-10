# ML Pattern Service
# Uses embeddings and classification for intelligent UI pattern recognition
# Leverages OpenAI embeddings API for similarity matching

require "openai"
require "json"

class MLPatternService
  EMBEDDING_MODEL = "text-embedding-3-small"
  
  def initialize
    @openai_client = OpenAIClient.client
  end

  # Generate embedding for element attributes
  def generate_embedding(element_attributes)
    # Create a descriptive text representation of the element
    text_representation = build_element_description(element_attributes)
    
    begin
      response = @openai_client.embeddings(
        parameters: {
          model: EMBEDDING_MODEL,
          input: text_representation
        }
      )
      
      embedding_data = response.dig("data", 0)
      embedding_data ? embedding_data["embedding"] : nil
    rescue => e
      Rails.logger.warn("Embedding generation failed: #{e.message}")
      nil
    end
  end

  # Find similar patterns using vector similarity (cosine similarity)
  def find_similar_patterns(element_attributes, limit: 5, threshold: 0.75)
    target_embedding = generate_embedding(element_attributes)
    return [] unless target_embedding
    
    # Get all stored pattern embeddings from database
    stored_patterns = ElementPatternEmbedding.all
    
    similarities = stored_patterns.map do |pattern|
      similarity = cosine_similarity(target_embedding, pattern.embedding_vector)
      {
        pattern: pattern,
        similarity: similarity,
        pattern_type: pattern.pattern_type,
        confidence: similarity
      }
    end
    
    # Filter by threshold and sort by similarity
    similarities
      .select { |s| s[:similarity] >= threshold }
      .sort_by { |s| -s[:similarity] }
      .first(limit)
  end

  # Store a new pattern embedding
  def store_pattern_embedding(element_attributes, pattern_type: nil, metadata: {})
    embedding = generate_embedding(element_attributes)
    return nil unless embedding
    
    # Determine pattern type if not provided
    pattern_type ||= classify_pattern_type(element_attributes)
    
    begin
      ElementPatternEmbedding.create!(
        pattern_type: pattern_type,
        element_attributes: element_attributes.to_json,
        embedding_vector: embedding,
        metadata: metadata.to_json,
        confidence: metadata[:confidence] || 0.7
      )
    rescue => e
      Rails.logger.warn("Failed to store pattern embedding: #{e.message}")
      nil
    end
  end

  # Classify element into pattern type using OpenAI
  def classify_pattern_type(element_attributes)
    description = build_element_description(element_attributes)
    
    prompt = <<~PROMPT
      Analyze this UI element and classify it into ONE of these pattern types:
      - search: Search inputs, search buttons, search containers
      - dropdown: Dropdown menus, select elements, popup menus
      - navigation: Navigation menus, nav bars, menu items
      - modal: Modal dialogs, overlays, popups
      - accordion: Expandable sections, collapsible content
      - autocomplete: Autocomplete inputs, suggestion lists
      - button: Action buttons, submit buttons, clickable buttons
      - link: Navigation links, anchor tags
      - form: Form inputs, form containers
      - other: Any other UI element type
      
      Element description: #{description}
      
      Respond with ONLY the pattern type name (e.g., "search", "dropdown", etc.)
    PROMPT
    
    begin
      response = @openai_client.chat(
        parameters: {
          model: "gpt-4o-mini",
          messages: [
            { role: "system", content: "You are a UI pattern classification expert. Respond with only the pattern type name." },
            { role: "user", content: prompt }
          ],
          temperature: 0.3,
          max_tokens: 20
        }
      )
      
      classification = response.dig("choices", 0, "message", "content")&.strip&.downcase
      # Validate classification
      valid_types = ['search', 'dropdown', 'navigation', 'modal', 'accordion', 'autocomplete', 'button', 'link', 'form', 'other']
      valid_types.include?(classification) ? classification : 'other'
    rescue => e
      Rails.logger.warn("Pattern classification failed: #{e.message}")
      'other'
    end
  end

  # Cluster similar patterns to learn new patterns
  def cluster_patterns(threshold: 0.8)
    all_patterns = ElementPatternEmbedding.all.to_a
    return [] if all_patterns.empty?
    
    clusters = []
    remaining = all_patterns.dup
    
    until remaining.empty?
      seed = remaining.shift
      cluster = [seed]
      
      remaining.select! do |pattern|
        similarity = cosine_similarity(seed.embedding_vector, pattern.embedding_vector)
        if similarity >= threshold
          cluster << pattern
          false # Remove from remaining
        else
          true # Keep in remaining
        end
      end
      
      clusters << {
        patterns: cluster,
        centroid: seed,
        size: cluster.size,
        pattern_type: seed.pattern_type
      }
    end
    
    clusters
  end

  private

  def build_element_description(element_attributes)
    attrs = element_attributes.is_a?(Hash) ? element_attributes : {}
    
    parts = []
    parts << "Tag: #{attrs[:tag] || attrs['tag']}" if attrs[:tag] || attrs['tag']
    parts << "Class: #{attrs[:class] || attrs['class']}" if attrs[:class] || attrs['class']
    parts << "ID: #{attrs[:id] || attrs['id']}" if attrs[:id] || attrs['id']
    parts << "Text: #{attrs[:text] || attrs['text']}" if attrs[:text] || attrs['text']
    parts << "Role: #{attrs[:role] || attrs['role']}" if attrs[:role] || attrs['role']
    parts << "Type: #{attrs[:type] || attrs['type']}" if attrs[:type] || attrs['type']
    parts << "Placeholder: #{attrs[:placeholder] || attrs['placeholder']}" if attrs[:placeholder] || attrs['placeholder']
    parts << "Title: #{attrs[:title] || attrs['title']}" if attrs[:title] || attrs['title']
    parts << "Aria-label: #{attrs[:'aria-label'] || attrs['aria-label']}" if attrs[:'aria-label'] || attrs['aria-label']
    
    parts.join(", ")
  end

  def cosine_similarity(vec1, vec2)
    return 0.0 unless vec1 && vec2
    return 0.0 unless vec1.is_a?(Array) && vec2.is_a?(Array)
    return 0.0 unless vec1.length == vec2.length
    
    dot_product = vec1.zip(vec2).sum { |a, b| a * b }
    magnitude1 = Math.sqrt(vec1.sum { |x| x * x })
    magnitude2 = Math.sqrt(vec2.sum { |x| x * x })
    
    return 0.0 if magnitude1.zero? || magnitude2.zero?
    
    dot_product / (magnitude1 * magnitude2)
  end
end



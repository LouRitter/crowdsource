# Pattern Cache Model
# Caches UI pattern matches per domain for faster recognition

class PatternCache < ApplicationRecord
  validates :domain, presence: true
  validates :pattern_type, presence: true
  validates :pattern_data, presence: true
  validates :last_seen_at, presence: true

  # Scope by domain
  scope :for_domain, ->(domain) { where(domain: domain) }
  
  # Scope by pattern type
  scope :by_pattern_type, ->(type) { where(pattern_type: type) }
  
  # Scope for recently seen patterns
  scope :recent, -> { where('last_seen_at > ?', 7.days.ago) }

  # Get pattern data as hash
  def pattern_hash
    pattern_data.is_a?(Hash) ? pattern_data : JSON.parse(pattern_data.to_json)
  end

  # Update last seen timestamp
  def touch_seen
    update(last_seen_at: Time.current)
  end
end



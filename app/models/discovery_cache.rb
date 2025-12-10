# Discovery Cache Model
# Caches discovered elements per URL/domain to avoid redundant discovery

require "digest"

class DiscoveryCache < ApplicationRecord
  validates :url_pattern, presence: true
  validates :domain, presence: true
  validates :discovered_elements, presence: true
  validates :cached_at, presence: true
  validates :expires_at, presence: true

  # Scope for active (non-expired) caches
  scope :active, -> { where('expires_at > ?', Time.current) }
  
  # Scope by domain
  scope :for_domain, ->(domain) { where(domain: domain) }

  # Check if cache is expired
  def expired?
    expires_at < Time.current
  end

  # Get discovered elements as array
  def elements_array
    discovered_elements.is_a?(Array) ? discovered_elements : JSON.parse(discovered_elements.to_json)
  end

  # Generate URL hash for indexing
  def self.generate_url_hash(url)
    Digest::MD5.hexdigest(url)
  end

  # Find or create cache entry
  def self.find_or_create_for_url(url, domain: nil)
    domain ||= URI.parse(url).host rescue 'unknown'
    url_hash = generate_url_hash(url)
    
    find_by(domain: domain, url_hash: url_hash) || create(
      url_pattern: url,
      domain: domain,
      url_hash: url_hash,
      discovered_elements: [],
      cached_at: Time.current,
      expires_at: Time.current + cache_ttl
    )
  end

  def self.cache_ttl
    ENV.fetch('DISCOVERY_CACHE_TTL_HOURS', '24').to_i.hours
  end
end


# Discovery Cache Service
# Manages caching of discovered elements, patterns, and strategy effectiveness

require "digest"
require "uri"

class DiscoveryCacheService
  DEFAULT_TTL = 24.hours

  def initialize
    @cache_ttl = ENV.fetch('DISCOVERY_CACHE_TTL_HOURS', '24').to_i.hours
  end

  # Cache discovered elements for a URL
  def cache_discovered_elements(url, discovered_elements, domain: nil)
    domain ||= extract_domain(url)
    return unless domain && discovered_elements.any?

    cache_entry = DiscoveryCache.find_or_create_for_url(url, domain: domain)
    cache_entry.update!(
      discovered_elements: discovered_elements,
      cached_at: Time.current,
      expires_at: Time.current + @cache_ttl
    )
    
    cache_entry
  rescue => e
    Rails.logger.warn("Failed to cache discovered elements: #{e.message}")
    nil
  end

  # Retrieve cached discovered elements for a URL
  def get_cached_elements(url, domain: nil)
    domain ||= extract_domain(url)
    return [] unless domain

    url_hash = DiscoveryCache.generate_url_hash(url)
    cache_entry = DiscoveryCache.active.find_by(domain: domain, url_hash: url_hash)
    
    return [] unless cache_entry && !cache_entry.expired?
    
    cache_entry.elements_array
  rescue => e
    Rails.logger.warn("Failed to retrieve cached elements: #{e.message}")
    []
  end

  # Cache UI pattern matches for a domain
  def cache_pattern(domain, pattern_type, pattern_data, confidence: 0.7)
    return unless domain && pattern_type && pattern_data

    cache_entry = PatternCache.find_or_initialize_by(
      domain: domain,
      pattern_type: pattern_type
    )
    
    cache_entry.update!(
      pattern_data: pattern_data,
      confidence_score: confidence,
      last_seen_at: Time.current
    )
    
    cache_entry
  rescue => e
    Rails.logger.warn("Failed to cache pattern: #{e.message}")
    nil
  end

  # Retrieve cached patterns for a domain
  def get_cached_patterns(domain, pattern_type: nil)
    return [] unless domain

    scope = PatternCache.for_domain(domain).recent
    scope = scope.by_pattern_type(pattern_type) if pattern_type
    
    scope.map(&:pattern_hash)
  rescue => e
    Rails.logger.warn("Failed to retrieve cached patterns: #{e.message}")
    []
  end

  # Record strategy effectiveness
  def record_strategy_effectiveness(domain, strategy, success: true, duration: nil)
    return unless domain && strategy

    effectiveness = StrategyEffectiveness.find_or_initialize_for(
      domain: domain,
      strategy: strategy
    )
    
    if success
      effectiveness.record_success(duration: duration)
    else
      effectiveness.record_failure
    end
    
    effectiveness
  rescue => e
    Rails.logger.warn("Failed to record strategy effectiveness: #{e.message}")
    nil
  end

  # Get most effective strategies for a domain
  def get_effective_strategies(domain, limit: 5)
    return [] unless domain

    StrategyEffectiveness
      .for_domain(domain)
      .effective
      .by_effectiveness
      .limit(limit)
      .map(&:strategy)
  rescue => e
    Rails.logger.warn("Failed to retrieve effective strategies: #{e.message}")
    []
  end

  # Get strategy recommendations for a domain based on cached effectiveness
  def recommend_strategies(domain, default_strategies: [:shadow_dom])
    return default_strategies unless domain

    effective = get_effective_strategies(domain, limit: 10)
    
    # Combine effective strategies with defaults, prioritizing effective ones
    if effective.any?
      (effective + default_strategies).uniq
    else
      default_strategies
    end
  rescue => e
    Rails.logger.warn("Failed to recommend strategies: #{e.message}")
    default_strategies
  end

  # Invalidate cache for a URL/domain
  def invalidate_cache(url: nil, domain: nil)
    if url
      domain ||= extract_domain(url)
      url_hash = DiscoveryCache.generate_url_hash(url)
      DiscoveryCache.where(domain: domain, url_hash: url_hash).destroy_all
    elsif domain
      DiscoveryCache.for_domain(domain).destroy_all
      PatternCache.for_domain(domain).destroy_all
    end
  rescue => e
    Rails.logger.warn("Failed to invalidate cache: #{e.message}")
  end

  # Clean up expired caches
  def cleanup_expired
    expired_count = DiscoveryCache.where('expires_at < ?', Time.current).delete_all
    Rails.logger.info("Cleaned up #{expired_count} expired discovery caches")
    expired_count
  rescue => e
    Rails.logger.warn("Failed to cleanup expired caches: #{e.message}")
    0
  end

  # Check if URL pattern has changed (for cache invalidation)
  def url_pattern_changed?(url, cached_url_pattern)
    return true unless cached_url_pattern
    
    # Simple comparison - can be enhanced with more sophisticated pattern matching
    url != cached_url_pattern
  end

  private

  def extract_domain(url)
    return nil unless url
    URI.parse(url).host rescue nil
  end
end



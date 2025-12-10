# Strategy Effectiveness Model
# Tracks which discovery strategies work best for each domain

class StrategyEffectiveness < ApplicationRecord
  validates :domain, presence: true
  validates :strategy, presence: true
  validates :last_updated, presence: true

  # Scope by domain
  scope :for_domain, ->(domain) { where(domain: domain) }
  
  # Scope for effective strategies (high success rate)
  scope :effective, -> { where('success_rate >= ?', 0.5) }
  
  # Scope ordered by success rate
  scope :by_effectiveness, -> { order(success_rate: :desc) }

  # Update effectiveness metrics
  def record_success(duration: nil)
    self.success_count += 1
    self.last_updated = Time.current
    
    if duration
      total_time = (average_time || 0) * (success_count + failure_count - 1) + duration
      total_count = success_count + failure_count
      self.average_time = total_time / total_count
    end
    
    update_success_rate
    save!
  end

  def record_failure
    self.failure_count += 1
    self.last_updated = Time.current
    update_success_rate
    save!
  end

  private

  def update_success_rate
    total = success_count + failure_count
    if total > 0
      self.success_rate = (success_count.to_f / total) * 100
    else
      self.success_rate = 0
    end
  end

  # Find or initialize effectiveness record
  def self.find_or_initialize_for(domain:, strategy:)
    find_or_initialize_by(domain: domain, strategy: strategy) do |record|
      record.last_updated = Time.current
      record.success_count = 0
      record.failure_count = 0
      record.average_time = 0
      record.success_rate = 0
    end
  end
end



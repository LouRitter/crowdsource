class Audit < ApplicationRecord
  include AuditStatuses

  has_many :audit_steps, dependent: :destroy

  validates :url, presence: true
  validates :goal, presence: true

  enum :status, {
    pending: AuditStatuses::PENDING,
    running: AuditStatuses::RUNNING,
    completed: AuditStatuses::COMPLETED,
    failed: AuditStatuses::FAILED,
    cancelled: AuditStatuses::CANCELLED
  }
  
  def cancelled?
    status == AuditStatuses::CANCELLED
  end
end


module AuditStatuses
  PENDING = "pending"
  RUNNING = "running"
  COMPLETED = "completed"
  FAILED = "failed"
  CANCELLED = "cancelled"

  ALL = [PENDING, RUNNING, COMPLETED, FAILED, CANCELLED].freeze
end

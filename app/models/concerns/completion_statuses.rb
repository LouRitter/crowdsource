module CompletionStatuses
  COMPLETED = "completed"
  LIKELY_COMPLETED = "likely_completed"
  INCOMPLETE = "incomplete"
  FAILED = "failed"

  ALL = [COMPLETED, LIKELY_COMPLETED, INCOMPLETE, FAILED].freeze

  def self.completed?(status)
    status == COMPLETED || status == LIKELY_COMPLETED
  end
end

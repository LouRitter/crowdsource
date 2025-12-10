class AuditStep < ApplicationRecord
  belongs_to :audit

  validates :audit, presence: true
  validates :step_number, presence: true
end





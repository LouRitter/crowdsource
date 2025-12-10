class AddCancelledStatusToAudits < ActiveRecord::Migration[8.1]
  def change
    # The status column is already a string, so it can accept "cancelled" without migration changes
    # We just need to update the model enum
  end
end

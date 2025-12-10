class CreateAuditsAndAuditSteps < ActiveRecord::Migration[8.1]
  def change
    create_table :audits do |t|
      t.string :url, null: false
      t.text :goal, null: false
      t.string :persona_key, default: "average_joe"
      t.string :status, default: "pending"
      t.jsonb :final_result
      t.timestamps
    end

    create_table :audit_steps do |t|
      t.references :audit, null: false, foreign_key: true, index: true
      t.integer :step_number
      t.text :thought
      t.string :tool_used
      t.jsonb :parameters
      t.string :url_before
      t.string :url_after
      t.text :feedback
      t.text :screenshot_base64
      t.text :dom_snapshot
      t.timestamps
    end

    add_index :audit_steps, :step_number
  end
end

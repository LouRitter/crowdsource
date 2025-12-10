class CreateStrategyEffectivenesses < ActiveRecord::Migration[8.1]
  def change
    create_table :strategy_effectivenesses do |t|
      t.string :domain, null: false, index: true
      t.string :strategy, null: false # e.g., 'shadow_dom', 'hover_reveal', 'visual_detection'
      t.integer :success_count, default: 0
      t.integer :failure_count, default: 0
      t.decimal :average_time, precision: 8, scale: 3 # in seconds
      t.decimal :success_rate, precision: 5, scale: 2 # percentage
      t.datetime :last_updated, null: false

      t.timestamps
    end

    add_index :strategy_effectivenesses, [:domain, :strategy], unique: true
    add_index :strategy_effectivenesses, :success_rate
  end
end



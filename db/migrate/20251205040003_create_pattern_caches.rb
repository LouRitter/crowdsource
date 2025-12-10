class CreatePatternCaches < ActiveRecord::Migration[8.1]
  def change
    create_table :pattern_caches do |t|
      t.string :domain, null: false, index: true
      t.string :pattern_type, null: false
      t.jsonb :pattern_data, null: false
      t.decimal :confidence_score, precision: 3, scale: 2, default: 0.7
      t.datetime :last_seen_at, null: false

      t.timestamps
    end

    add_index :pattern_caches, [:domain, :pattern_type]
    add_index :pattern_caches, :last_seen_at
  end
end



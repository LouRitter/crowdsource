class CreatePatternSources < ActiveRecord::Migration[8.1]
  def change
    create_table :pattern_sources do |t|
      t.references :ui_pattern, null: false, foreign_key: true
      t.string :url
      t.string :title
      t.datetime :scraped_at

      t.timestamps
    end
  end
end

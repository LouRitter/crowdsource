class CreateUiPatterns < ActiveRecord::Migration[8.1]
  def change
    create_table :ui_patterns do |t|
      t.string :name
      t.string :category
      t.jsonb :structure_markers
      t.jsonb :literacy_cues
      t.text :detection_rules

      t.timestamps
    end
  end
end

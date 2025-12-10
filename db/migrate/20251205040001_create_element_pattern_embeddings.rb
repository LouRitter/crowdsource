class CreateElementPatternEmbeddings < ActiveRecord::Migration[8.1]
  def up
    unless table_exists?(:element_pattern_embeddings)
      create_table :element_pattern_embeddings do |t|
        t.string :pattern_type, null: false
        t.jsonb :element_attributes, null: false
        t.jsonb :embedding_vector, null: false
        t.jsonb :metadata, default: {}
        t.decimal :confidence, precision: 3, scale: 2, default: 0.7

        t.timestamps
      end
    end

    add_index :element_pattern_embeddings, :pattern_type, if_not_exists: true
    add_index :element_pattern_embeddings, :created_at, if_not_exists: true
  end

  def down
    drop_table :element_pattern_embeddings, if_exists: true
  end
end


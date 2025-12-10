class CreateDiscoveryCaches < ActiveRecord::Migration[8.1]
  def change
    create_table :discovery_caches do |t|
      t.string :url_pattern, null: false
      t.string :domain, null: false, index: true
      t.jsonb :discovered_elements, null: false, default: []
      t.datetime :cached_at, null: false
      t.datetime :expires_at, null: false
      t.string :url_hash, index: true # For fast lookups

      t.timestamps
    end

    add_index :discovery_caches, [:domain, :url_hash], unique: true
    add_index :discovery_caches, :expires_at
  end
end



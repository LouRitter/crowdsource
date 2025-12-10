namespace :db do
  desc "Fix duplicate index issue in element_pattern_embeddings migration"
  task fix_element_pattern_index: :environment do
    connection = ActiveRecord::Base.connection
    
    # Check if table exists
    if connection.table_exists?(:element_pattern_embeddings)
      puts "Table element_pattern_embeddings exists"
      
      # Check for duplicate index
      indexes = connection.indexes(:element_pattern_embeddings)
      pattern_type_indexes = indexes.select { |idx| idx.columns.include?('pattern_type') }
      
      if pattern_type_indexes.length > 1
        puts "Found #{pattern_type_indexes.length} indexes on pattern_type, removing duplicates..."
        
        # Keep the first one, remove others
        pattern_type_indexes[1..-1].each do |idx|
          begin
            connection.remove_index(:element_pattern_embeddings, name: idx.name)
            puts "Removed duplicate index: #{idx.name}"
          rescue => e
            puts "Error removing index #{idx.name}: #{e.message}"
          end
        end
      else
        puts "No duplicate indexes found"
      end
    else
      puts "Table element_pattern_embeddings does not exist"
    end
  end
end



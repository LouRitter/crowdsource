class PatternSource < ApplicationRecord
  belongs_to :ui_pattern

  validates :url, presence: true
  validates :title, presence: true
  validates :scraped_at, presence: true
end





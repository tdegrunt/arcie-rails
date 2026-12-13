class Contact < ApplicationRecord
  belongs_to :contactable, polymorphic: true

  validates :city, length: {maximum: 10}
end

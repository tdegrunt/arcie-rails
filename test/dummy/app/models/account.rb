class Account < ApplicationRecord
  has_many :locations
  has_many :orders

  arcie_importable allow: [:id, :name]
end

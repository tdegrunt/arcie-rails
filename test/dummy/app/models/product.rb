class Product < ApplicationRecord
  arcie_importable deny: [:id, /_at\z/], unique_by: [[:number]]
  # A supplier's price list, with its own headers
  arcie_importable :supplier, allow: [:number, :name], unique_by: [[:number]],
    columns: {number: {header: "Artikelnummer"}, name: {header: "Omschrijving"}}

  validates :name, :number, presence: true
end

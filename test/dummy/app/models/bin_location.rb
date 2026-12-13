class BinLocation < ApplicationRecord
  belongs_to :location

  # Deny the nested location columns, but allow the location_id foreign key
  arcie_importable deny: ["location_*"], allow: [:location_id]
end

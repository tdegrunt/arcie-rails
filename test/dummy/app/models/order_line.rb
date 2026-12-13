class OrderLine < ApplicationRecord
  belongs_to :order
  belongs_to :product

  arcie_importable allow: [:order_id, :product_id, :position, :quantity]
end

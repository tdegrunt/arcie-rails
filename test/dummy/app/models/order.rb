class Order < ApplicationRecord
  belongs_to :account
  has_many :contacts, as: :contactable
  has_many :order_lines

  accepts_nested_attributes_for :contacts
  accepts_nested_attributes_for :order_lines

  validates :customer_reference_number, presence: true

  arcie_importable deny: [:id, /_at\z/, "account_*", :contact_country_code], allow: [:account_id]
end

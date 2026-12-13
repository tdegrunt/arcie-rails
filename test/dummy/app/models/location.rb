class Location < ApplicationRecord
  belongs_to :account
  has_many :bin_locations

  # String primary key, so the id has to be imported. Nested account and bin
  # location columns are denied, but the account_id foreign key is allowed
  arcie_importable deny: ["account_*", "bin_location_*"], allow: [:account_id]

  # Imported into an account, whose locations it is: the account is the import's target
  arcie_importable :account, target_scope: -> { Account.all }, scope: ->(account) { account.locations },
    deny: ["account_*", "bin_location_*"]
end

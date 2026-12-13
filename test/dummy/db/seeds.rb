# Demo data for the development server. The core gem's
# test/fixtures/files/all_bins.csv (40,000 rows) imports into this location.
#
# The first user is the current user, see ApplicationController
User.create!(first_name: "Demo", last_name: "User", email: "demo@example.com")
User.create!(first_name: "Other", last_name: "User", email: "other@example.com")

account = Account.create!(name: "Demo account")
Location.create!(id: "23518fda-74ad-4c87-85f8-5c795c0c968e", account: account, name: "CSV warehouse")

Product.create!(name: "iPhone 13", number: "IPHONE13", price_cents: 79900)
Product.create!(name: "iPhone 11", number: "IPHONE11", price_cents: 49900)

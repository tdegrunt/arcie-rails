# Mirrors the core gem's test schema (test/models.rb), plus timestamps and
# prices to show column exclusion patterns. The arcie and mensa tables come
# from their engines' migrations, see config/environment.rb.
ActiveRecord::Schema.define do
  postgresql = connection.adapter_name.match?(/postg/i)
  # Mensa's fuzzy search, which falls back to its basic search on the other databases
  enable_extension "pg_trgm" if postgresql

  # uuid ids on PostgreSQL, as the app's other tables have there (see config/application.rb),
  # bigint elsewhere: mensa's and arcie's migrations reference users with the type of their id
  create_table :users, id: (postgresql ? :uuid : :primary_key), force: true do |t|
    t.string :first_name
    t.string :last_name
    t.string :email
    t.timestamps
  end

  create_table :accounts, force: true do |t|
    t.string :name
  end

  create_table :locations, id: :string, force: true do |t|
    t.references :account, null: false
    t.string :name
  end

  create_table :bin_locations, force: true do |t|
    t.references :location, null: false, type: :string
    t.string :name
    t.string :purpose
    t.integer :zone
    t.integer :walkway
    t.integer :aisle
    t.integer :rack
    t.integer :shelf
    t.integer :section
    t.integer :bin
    t.index [:location_id, :name], unique: true
  end

  create_table :products, force: true do |t|
    t.string :name
    t.string :number
    t.integer :price_cents
    t.timestamps
    t.index :number, unique: true
  end

  create_table :external_products, id: false, force: true do |t|
    t.string :name
    t.string :number
    t.index :number, unique: true
  end

  create_table :orders, force: true do |t|
    t.references :account, null: false
    t.string :customer_reference_number
    t.string :state
    t.timestamps
    t.index :customer_reference_number, unique: true
  end

  create_table :contacts, force: true do |t|
    t.references :contactable, polymorphic: true, null: false
    t.string :kind
    t.string :first_name
    t.string :last_name
    t.string :postal_code
    t.string :city
    t.string :country_code
    t.index [:contactable_type, :contactable_id, :kind], unique: true
  end

  create_table :order_lines, force: true do |t|
    t.references :order, null: false
    t.references :product, null: false
    t.integer :position
    t.integer :quantity
    t.index [:order_id, :position], unique: true
  end
end

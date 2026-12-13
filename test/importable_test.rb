require "test_helper"

class ImportableTest < ActiveSupport::TestCase
  test "registers importers by key, sorted by label" do
    assert_equal %w[account bin_location external_product location location-account order_line order product product-supplier orders_sales_order], Arcie::Rails.importables.keys
    assert_equal Orders::SalesOrder, Arcie::Rails.importable("orders_sales_order").model
    assert_equal Product.arcie_importable_definition(:supplier), Arcie::Rails.importable("product-supplier")
  end

  test "does not register models without arcie_importable" do
    assert_raises(ActiveRecord::RecordNotFound) { Arcie::Rails.importable("contact") }
    assert_raises(ActiveRecord::RecordNotFound) { Arcie::Rails.importable("Kernel") }
  end

  test "builds an importer with the declared column patterns" do
    assert_equal %i[name number price_cents], Product.arcie_importer.all_columns
    assert_equal %i[account_id customer_reference_number state contact_kind contact_first_name contact_last_name contact_postal_code contact_city order_line_product_id order_line_position order_line_quantity], Order.arcie_importer.all_columns
    assert_includes Orders::SalesOrder.arcie_importer.all_columns, :contact_country_code
    assert_equal %i[id location_id name purpose zone walkway aisle rack shelf section bin], BinLocation.arcie_importer.all_columns
  end

  test "labels default to the human plural model name" do
    assert_equal "Products", Product.arcie_importable_definition.label
    assert_equal "Orders", Order.arcie_importable_definition.label
    assert_equal "Sales orders", Orders::SalesOrder.arcie_importable_definition.label
  end

  test "calls a label that's a Proc each time" do
    names = %w[First Second]
    definition = Product.arcie_importable_definition.with(label: -> { names.shift })

    assert_equal "First", definition.label
    assert_equal "Second", definition.label
  end

  test "labels a named importer with its name" do
    assert_equal "Products (Supplier)", Product.arcie_importable_definition(:supplier).label
  end

  test "rejects unknown options" do
    error = assert_raises(ArgumentError) do
      Class.new(ActiveRecord::Base) { arcie_importable except: [:id] }
    end
    assert_match(/except/, error.message)
  end

  test "passes the columns' options to the importer, and keeps after_import" do
    after_import = ->(inserted:, updated:) {}
    model = Class.new(Product) do
      def self.name = "MappedProduct"
      arcie_importable columns: {number: {header: "Artikelnummer"}}, after_import: after_import
    end

    assert_equal "Artikelnummer", model.arcie_importer.header_for(:number)
    assert_equal after_import, model.arcie_importable_definition.after_import
  ensure
    Arcie::Rails.send(:registry).delete("mapped_product")
  end

  test "keeps a model's importers apart" do
    assert_equal %i[name number price_cents], Product.arcie_importer.all_columns
    assert_equal %i[name number], Product.arcie_importer(:supplier).all_columns
    assert_equal "Artikelnummer", Product.arcie_importer(:supplier).header_for(:number)
    assert_equal "number", Product.arcie_importer.header_for(:number)
    assert_raises(KeyError) { Product.arcie_importer(:unknown) }
  end

  test "a subclass's importers don't change its parent's" do
    model = Class.new(Product) do
      def self.name = "SubProduct"
      arcie_importable :other, allow: [:name]
    end

    assert_equal [nil, :supplier, :other], model.arcie_definitions.keys
    assert_equal [nil, :supplier], Product.arcie_definitions.keys
  ensure
    Arcie::Rails.send(:registry).delete("sub_product-other")
  end

  test "evaluates the scope on the model" do
    model = Class.new(Product) do
      def self.name = "ScopedProduct"
      arcie_importable scope: -> { where(number: "A1") }
    end

    assert_equal model.where(number: "A1").to_sql, model.arcie_importer.scope_or_model.to_sql
  ensure
    Arcie::Rails.send(:registry).delete("scoped_product")
  end

  test "an importer with a target_scope builds its importer in the target's scope" do
    account = Account.create!(name: "Acme")
    scope = Location.arcie_importer(:account, target: account).scope_or_model

    assert_equal account.locations.to_a, scope.to_a
    assert_equal account.id, scope.where_values_hash["account_id"]
  end

  test "an importer with a target_scope needs a target" do
    error = assert_raises(ArgumentError) { Location.arcie_importer(:account) }
    assert_equal "location-account imports into a target", error.message
  end

  test "target? and target_class" do
    definition = Location.arcie_importable_definition(:account)

    assert definition.target?
    assert_equal Account, definition.target_class
    refute Location.arcie_importable_definition.target?
  end

  test "a scope without a parameter is evaluated on the model as before" do
    model = Class.new(Product) do
      def self.name = "ScopedProduct"
      arcie_importable scope: -> { where(number: "A1") }
    end

    assert_equal model.where(number: "A1").to_sql, model.arcie_importer(target: nil).scope_or_model.to_sql
  ensure
    Arcie::Rails.send(:registry).delete("scoped_product")
  end

  test "after_import gets the target when it asks for it" do
    account = Account.create!(name: "Acme")
    seen = []
    with_target = Location.arcie_importable_definition(:account).with(after_import: ->(inserted:, updated:, target:) { seen << [inserted, updated, target] })
    without_target = Location.arcie_importable_definition(:account).with(after_import: ->(inserted:, updated:) { seen << [inserted, updated] })

    with_target.call_after_import(inserted: [1], updated: [2], target: account)
    without_target.call_after_import(inserted: [1], updated: [2], target: account)

    assert_equal [[[1], [2], account], [[1], [2]]], seen
  end

  test "after_import taking **options gets the target too" do
    account = Account.create!(name: "Acme")
    seen = []
    definition = Location.arcie_importable_definition(:account).with(after_import: ->(**options) { seen << options })

    definition.call_after_import(inserted: [1], updated: [2], target: account)

    assert_equal [{inserted: [1], updated: [2], target: account}], seen
  end

  test "importing into a target's association builds no records into it, so nothing is deprecated" do
    account = Account.create!(name: "Mine")
    importer = Location.arcie_importable_definition(:account).importer(target: account)

    assert_not importer.scope_or_model.is_a?(ActiveRecord::Associations::CollectionProxy)
    assert_not_deprecated(ActiveRecord.deprecator) do
      importer.import(StringIO.new("id,name\nL1,Hall\n"))
    end
    assert_equal account.id, Location.find("L1").account_id
  end

  test "a filtered association of a target is a plain relation keeping its conditions and foreign key" do
    account = Account.create!(name: "Mine")
    definition = Location.arcie_importable_definition(:account).with(scope: ->(target) { target.locations.where(name: "Hall") })
    importer = definition.importer(target: account)
    relation = importer.scope_or_model

    assert_not relation.is_a?(ActiveRecord::Associations::CollectionProxy)
    assert_not relation.is_a?(ActiveRecord::AssociationRelation)
    assert_equal({"account_id" => account.id, "name" => "Hall"}, relation.where_values_hash)
    assert_not_deprecated(ActiveRecord.deprecator) do
      importer.import(StringIO.new("id,name\nL2,Hall\n"))
    end
    assert_equal account.id, Location.find("L2").account_id
  end
end

require "test_helper"
require "zlib"

class ImportTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    Product.create!(name: "Old name", number: "P1")
  end

  test "test import rolls back and reports every row" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,New name\nP2,\nP3,Third\n")

    refute import.test!

    assert_equal "test_failed", import.status
    assert_equal 2, import.imported_count
    assert_equal 1, import.failed_count
    assert_equal [2], import.failed_row_numbers
    assert_equal({"name" => ["can't be blank"]}, import.results_by_row[2]["errors"])
    assert import.tested_at
    assert_equal "Old name", Product.find_by!(number: "P1").name
    assert_equal 1, Product.count
  end

  test "test import passes when every row would import" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Second\n")

    assert import.test!
    assert_equal "test_passed", import.status
    assert_equal 1, Product.count
  end

  test "import writes valid rows and reports failed rows" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,New name\nP2,\n")

    refute import.import!

    assert_equal "import_failed", import.status
    assert_equal "New name", Product.find_by!(number: "P1").name
    assert_equal Product.find_by!(number: "P1").id.to_s, import.results_by_row[1]["id"]
    assert_equal 2, import.processed_count
    assert import.imported_at
  end

  test "counts the rows of the CSV" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\n# a comment\nP1,\"Multi\nline\"\nP2,Two\n")

    assert_equal 2, import.rows_count
  end

  test "runs in the background, once at a time" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Second\n")

    assert import.start!(test: true)
    assert_equal "testing", import.status
    refute import.start!(test: false)
    assert_enqueued_jobs 1, only: Arcie::ImportJob

    perform_enqueued_jobs
    assert_equal "test_passed", import.reload.status
    assert_equal 1, import.processed_count

    progress, refresh = capture_turbo_stream_broadcasts(import)
    assert_equal "replace", progress["action"]
    assert_equal "progress_import_#{import.id}", progress["target"]
    assert_equal "refresh", refresh["action"]
  end

  test "skips a job that was stopped before it ran" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Second\n")
    import.start!(test: false)
    assert import.stop!
    refute import.stop!

    perform_enqueued_jobs

    assert_equal "draft", import.reload.status
    assert_nil Product.find_by(number: "P2")
  end

  test "counts as stalled without progress" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Second\n")
    import.start!(test: true)
    refute import.stalled?

    travel Arcie::Rails.stalled_after + 1 do
      assert import.stalled?
    end
  end

  test "writes the results of large files in batches" do
    rows = (1..2500).map { |number| "N#{number},#{"Name" unless number == 1234}" }
    import = Arcie::Import.create!(resource: "product", data: "number,name\n#{rows.join("\n")}\n")

    refute import.test!

    assert_equal 2500, import.row_results.count
    assert_equal [1234], import.failed_row_numbers
    assert_equal 2500, import.processed_count
  end

  test "import ignores excluded columns" do
    import = Arcie::Import.create!(resource: "product", data: "id,number,name,created_at\n999,P1,New name,2000-01-01\n")

    assert import.import!
    product = Product.find_by!(number: "P1")
    refute_equal 999, product.id
    refute_equal 2000, product.created_at.year
  end

  test "records errors that stop the import, and rolls everything back" do
    import = Arcie::Import.create!(resource: "product", data: "unknown\nvalue\n")

    refute import.import!

    assert_equal "import_failed", import.status
    assert_match(/Headers do not match/, import.error_message)
    assert_equal 0, import.imported_count
  end

  test "a run attaches the file with each row's outcome, which editing the table removes" do
    import = Arcie::Import.create!(resource: "product", filename: "p.csv", data: "number,name\nP9,Watch\nP2,\n")
    import.test!

    assert_equal "p-results.csv", import.results.filename.to_s
    assert_equal "number,name,Result\nP9,Watch,Inserted\nP2,,Name can't be blank\n", import.results.download.force_encoding("UTF-8")

    import.update_rows(headers: ["number", "name"], columns: [0, 1], changed: {2 => ["P2", "Tablet"]})
    refute import.reload.results.attached?
  end

  test "editing the rows resets the results" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,\n")
    import.test!

    assert import.update_rows(headers: ["number", "name"], columns: [0, 1], changed: {1 => ["P2", "Fixed"]})

    assert_equal "draft", import.status
    assert_nil import.failed_count
    assert_equal "number,name\nP2,Fixed\n", import.data
    assert import.test!
  end

  test "update_rows puts added rows where they were inserted, chains of them too" do
    import = Arcie::Import.create!(resource: "product", data: "number\nP1\nP2\nP3\n")

    assert import.update_rows(headers: ["number"], columns: [0], added: [
      {id: "r_n", after: nil, values: ["N1"]},
      {id: "r_x", after: 2, values: ["A2"]},
      {id: "r_y", after: "r_x", values: ["A3"]}
    ])

    assert_equal "number\nN1\nP1\nP2\nA2\nA3\nP3\n", import.data
  end

  test "update_rows puts a row added after a removed row where it was, and one after an unknown id at the end" do
    import = Arcie::Import.create!(resource: "product", data: "number\nP1\nP2\nP3\n")

    assert import.update_rows(headers: ["number"], columns: [0], removed: [2], added: [
      {after: 2, values: ["A"]},
      {after: "r_nowhere", values: ["Z"]}
    ])

    assert_equal "number\nP1\nA\nP3\nZ\n", import.data
  end

  test "update_rows writes a long chain of added rows" do
    import = Arcie::Import.create!(resource: "product", data: "number\nP1\nP2\n")
    added = (1..10_000).map { |i| {id: "r_#{i}", after: (i == 1) ? 1 : "r_#{i - 1}", values: ["A#{i}"]} }

    assert import.update_rows(headers: ["number"], columns: [0], added: added)

    lines = import.data.lines.map(&:chomp)
    assert_equal ["number", "P1", "A1", "A2"], lines.first(4)
    assert_equal ["A10000", "P2"], lines.last(2)
    assert_equal 10_002, import.rows_count
  end

  test "update_rows neither loops nor drops added rows that follow themselves" do
    import = Arcie::Import.create!(resource: "product", data: "number\nP1\n")

    assert import.update_rows(headers: ["number"], columns: [0], added: [
      {id: "r_a", after: "r_a", values: ["A"]},
      {id: "r_b", after: "r_c", values: ["B"]},
      {id: "r_c", after: "r_b", values: ["C"]}
    ])

    assert_equal ["number", "P1", "A", "B", "C"].sort, import.data.lines.map(&:chomp).sort
    assert_equal "number\nP1\n", import.data.lines.first(2).join
    assert_equal 4, import.rows_count
  end

  test "builds a new import from the failed rows" do
    import = Arcie::Import.create!(resource: "product", filename: "p.csv", data: "number,name\nP1,Ok\nP2,\nP3,\n")
    import.import!

    retry_import = import.failed_rows_import

    assert_equal "number,name\nP2,\nP3,\n", retry_import.data
    assert_equal "product", retry_import.resource
    assert retry_import.save
  end

  test "an import into a target imports into the target's records" do
    account, other = Account.create!(name: "Mine"), Account.create!(name: "Other")
    other.locations.create!(id: "L9", name: "Elsewhere")
    import = Arcie::Import.create!(resource: "location-account", target: account, data: "id,name\nL1,Hall\n")

    import.import!

    assert_equal "imported", import.status
    assert_equal account.id, Location.find("L1").account_id
    assert_equal ["L9"], other.locations.pluck(:id)
  end

  test "an import of a target importer needs a target of its class" do
    import = Arcie::Import.new(resource: "location-account", data: "id,name\n")
    refute import.valid?
    assert import.errors.of_kind?(:target, :blank)

    import.target = Product.first
    refute import.valid?
    assert import.errors.of_kind?(:target, :invalid)

    import.target = Account.create!(name: "Mine")
    assert import.valid?
  end

  test "an import of an importer without a target has none" do
    import = Arcie::Import.new(resource: "product", data: "number,name\n", target: Account.create!(name: "Mine"))

    refute import.valid?
    assert import.errors.of_kind?(:target, :present)
  end

  test "retrying failed rows keeps the target" do
    account = Account.create!(name: "Mine")
    import = Arcie::Import.create!(resource: "location-account", target: account, data: "id,name\nL1,\n")
    import.import!

    assert_equal account, import.failed_rows_import.target
  end

  test "starting from current data exports the target's records only" do
    account, other = Account.create!(name: "Mine"), Account.create!(name: "Other")
    account.locations.create!(id: "L1", name: "Hall")
    other.locations.create!(id: "L9", name: "Elsewhere")
    import = Arcie::Rails.imports.new(resource: "location-account", target: account)

    assert import.start_export!
    assert_equal 1, import.reload.rows_count
    perform_enqueued_jobs

    assert_includes import.reload.data, "L1"
    assert_not_includes import.data, "L9"
  end

  test "after_import is given the target" do
    account = Account.create!(name: "Mine")
    calls = []
    saved = Location.arcie_definitions
    definition = saved[:account]
    Location.arcie_definitions = saved.merge(account: definition.with(after_import: ->(inserted:, updated:, target:) { calls << [inserted, target] }))
    begin
      Arcie::Import.create!(resource: "location-account", target: account, data: "id,name\nL1,Hall\n").import!
    ensure
      Location.arcie_definitions = saved
    end

    assert_equal [[["L1"], account]], calls
  end

  test "an export of a target importer is refused" do
    export = Arcie::Export.new(resource: "location-account")

    refute export.valid?
    assert_includes export.errors[:resource], "imports into a record, so it isn't exported on its own"
  end

  test "validates the resource is importable" do
    import = Arcie::Import.new(resource: "contact", data: "kind\n")

    refute import.valid?
    assert_includes import.errors[:resource], "is not importable"
  end

  test "after an import, calls after_import with the records it inserted and updated" do
    calls = []
    after_import = ->(inserted:, updated:) { calls << {inserted: inserted, updated: updated} }
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,New name\nP2,\nP3,Third\n")

    with_product_options(after_import: after_import) { import.import! }

    assert_equal [{inserted: [Product.find_by!(number: "P3").id.to_s], updated: [Product.find_by!(number: "P1").id.to_s]}], calls
    assert_equal [false, nil, true], import.row_results.order(:row_number).pluck(:inserted)
  end

  test "a small file is tested at once, as testing meanwhile" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Second\n")
    statuses = []
    import.define_singleton_method(:broadcast_progress) { |_processed| statuses << status }

    assert_no_enqueued_jobs { assert import.test_soon! }

    assert_equal "test_passed", import.status
    assert_equal ["testing"], statuses.uniq
  end

  test "edit current data exports in the background" do
    import = Arcie::Rails.imports.new(resource: "product")

    assert import.start_export!

    import.reload
    assert_equal "exporting", import.status
    assert_not import.file.attached?
    assert_equal Product.count, import.rows_count
    assert import.valid?

    perform_enqueued_jobs

    import.reload
    assert_equal "draft", import.status
    assert_equal "name,number,price_cents\nOld name,P1,\n", import.data
    assert_equal 1, import.rows_count
  end

  test "a failed export leaves the import failed" do
    import = Arcie::Rails.imports.new(resource: "product")
    import.start_export!

    failing = Module.new { def export(*) = raise("boom") }
    Arcie::Importer.prepend(failing)
    begin
      assert_raises(RuntimeError) { perform_enqueued_jobs }
    ensure
      failing.send(:remove_method, :export)
    end

    import.reload
    assert_equal "export_failed", import.status
    assert_equal "RuntimeError: boom", import.error_message
    assert_not import.file.attached?
    assert_nil import.data
  end

  test "the run hooks aren't called for an export" do
    calls = []
    Arcie::Rails.after_run = ->(import) { calls << :after_run }
    Arcie::Rails.on_progress = ->(import, processed) { calls << :on_progress }

    Arcie::Rails.imports.new(resource: "product").start_export!
    perform_enqueued_jobs

    assert_empty calls
  ensure
    Arcie::Rails.after_run = nil
    Arcie::Rails.on_progress = nil
  end

  test "an import deleted while it is written ends its job quietly" do
    Arcie::Rails.imports.new(resource: "product").start_export!
    deleting = Module.new do
      def export(*)
        super.tap { Arcie::Import.delete_all }
      end
    end
    attachments = ActiveStorage::Attachment.count
    Arcie::Importer.prepend(deleting)
    begin
      assert_nothing_raised { perform_enqueued_jobs }
    ensure
      deleting.send(:remove_method, :export)
    end

    assert_equal 0, Arcie::Import.count
    assert_equal attachments, ActiveStorage::Attachment.count
  end

  test "an import being exported can't be stopped" do
    import = Arcie::Rails.imports.new(resource: "product")
    import.start_export!

    assert import.exporting?
    assert_not import.stop!
    assert_equal "exporting", import.reload.status
  end

  test "the job reports its progress at the start, then at most once per percent" do
    reports = []
    Arcie::Rails.on_progress = ->(import, processed) { reports << processed }
    rows = (1..3000).map { |number| "N#{number},Name #{number}" }
    import = Arcie::Import.create!(resource: "product", data: "number,name\n#{rows.join("\n")}\n")

    import.start!(test: true)
    perform_enqueued_jobs

    assert_equal [0, 1000, 2000, 3000], reports
  ensure
    Arcie::Rails.on_progress = nil
  end

  test "a test import in the request doesn't report progress" do
    reports = []
    Arcie::Rails.on_progress = ->(import, processed) { reports << processed }

    Arcie::Import.create!(resource: "product", data: "number,name\nP2,Second\n").test_soon!

    assert_empty reports
  ensure
    Arcie::Rails.on_progress = nil
  end

  test "the job calls after_run when it's done" do
    runs = []
    Arcie::Rails.after_run = ->(import) { runs << import.status }
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Second\n")

    import.start!(test: true)
    perform_enqueued_jobs

    assert_equal ["test_passed"], runs
  ensure
    Arcie::Rails.after_run = nil
  end

  test "a test import doesn't call after_import" do
    calls = []
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Second\n")

    with_product_options(after_import: ->(**ids) { calls << ids }) { import.test! }

    assert_empty calls
  end

  test "an import that imports nothing doesn't call after_import" do
    calls = []
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,\n")

    with_product_options(after_import: ->(**ids) { calls << ids }) { import.import! }

    assert_empty calls
  end

  test "imports with a model's named importer" do
    import = Arcie::Import.create!(resource: "product-supplier", data: "Artikelnummer,Omschrijving\nP1,Supplied\nP2,New\n")

    assert import.import!

    assert_equal "Supplied", Product.find_by!(number: "P1").name
    assert_equal "New", Product.find_by!(number: "P2").name
  end

  test "imports with the declared columns' headers and converters" do
    columns = {number: {header: "Artikelnummer"}, name: {header: "Omschrijving", convert: ->(value) { value.upcase }}}
    import = Arcie::Import.create!(resource: "product", data: "Artikelnummer,Omschrijving\nP2,second\n")

    with_product_options(columns: columns) { assert import.import! }

    assert_equal "SECOND", Product.find_by!(number: "P2").name
  end
end

class NestedImportTest < ActiveSupport::TestCase
  setup do
    @account = Account.create!(name: "Acme")
    @product = Product.create!(name: "Phone", number: "P1")
  end

  test "reports nested polymorphic contact errors under their CSV column" do
    import = Arcie::Import.create!(resource: "order", data: <<~CSV)
      account_id,customer_reference_number,contact_kind,contact_city,order_line_product_id,order_line_position,order_line_quantity
      #{@account.id},TOM1,delivery,Baarn,#{@product.id},1,2
      #{@account.id},TOM2,delivery,Much too long a city,#{@product.id},1,1
    CSV

    refute import.import!

    assert_equal ["is too long (maximum is 10 characters)"], import.results_by_row[2]["errors"]["contact_city"]
    order = Order.find_by!(customer_reference_number: "TOM1")
    assert_equal "Order", order.contacts.first.contactable_type
    assert_equal 2, order.order_lines.first.quantity
  end

  test "ignores excluded nested columns" do
    import = Arcie::Import.create!(resource: "order", data: "account_id,customer_reference_number,contact_kind,contact_country_code\n#{@account.id},TOM1,delivery,NL\n")

    assert import.import!
    assert_nil Order.find_by!(customer_reference_number: "TOM1").contacts.first.country_code
  end

  test "imports models with a string primary key and without a primary key" do
    location = Arcie::Import.create!(resource: "location", data: "id,account_id,name\nwh-1,#{@account.id},Warehouse\n")
    external = Arcie::Import.create!(resource: "external_product", data: "number,name\nEXT1,External\n")

    assert location.import!
    assert external.import!
    assert_equal "Warehouse", Location.find("wh-1").name
    assert_equal({1 => {"id" => nil}}, external.results_by_row)
  end

  test "test imports 40,000 bin locations" do
    # The header and the first 40,000 rows of the benchmark's fixture
    data = Zlib::GzipReader.open(File.expand_path("fixtures/files/bin_locations_400k.csv.gz", __dir__)) { |gz| Array.new(40_001) { gz.gets }.join }
    Location.create!(id: CSV.parse(data, headers: true).first["location_id"], account: @account, name: "CSV warehouse")
    import = Arcie::Import.create!(resource: "bin_location", filename: "bin_locations.csv", data: data)

    assert import.test!
    assert_equal 40_000, import.imported_count
    assert_equal 0, BinLocation.count
  end
end

class RowErrorImportTest < ActiveSupport::TestCase
  test "reports the row that stopped the import with a database error" do
    location = Location.create!(id: "wh-1", account: Account.create!(name: "Acme"), name: "Warehouse")
    first = BinLocation.create!(location: location, name: "A1")
    second = BinLocation.create!(location: location, name: "A2")
    # Row 2 renames the second bin to the first bin's name, which breaks the unique index
    import = Arcie::Import.create!(resource: "bin_location", data: <<~CSV)
      id,location_id,name,zone
      #{first.id},wh-1,A1,1
      #{second.id},wh-1,A1,2
      ,wh-1,A3,3
    CSV

    refute import.test!

    assert_equal "test_failed", import.status
    assert_equal 2, import.stopped_at_row
    assert_match(/\ARow 2: ActiveRecord::RecordNotUnique: /, import.error_message)
    assert_equal [2], import.failed_row_numbers
    # Each database's words for it: PostgreSQL's, MySQL's and MariaDB's, SQLite's
    assert_match(/\AActiveRecord::RecordNotUnique: .*(duplicate key value violates unique constraint|Duplicate entry 'wh-1-A1'|UNIQUE constraint failed)/, import.results_by_row[2]["errors"]["base"].first)
    assert_equal 0, import.imported_count
    assert_nil first.reload.zone
  end
end

# Without transactional tests, so the results connection sees the import, as in production
class StopImportTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  self.use_transactional_tests = false

  # Stops the import from another process, once the first batch is written
  module StopAfterFirstBatch
    def broadcast_progress(processed)
      Arcie::RowResult.connection.exec_update("UPDATE arcie_imports SET status = 'draft', job_id = NULL WHERE id = #{Arcie::RowResult.connection.quote(id)}") if processed == 1000
      super
    end
  end

  teardown do
    Arcie::RowResult.delete_all
    Arcie::Import.delete_all
    Product.delete_all
  end

  test "stops a running import, which rolls back at its next batch" do
    # SQLite has one writer at a time: another process can't stop an import while it runs, see Arcie::ResultsRecord
    skip "a running import can't be stopped on SQLite" unless Arcie::ResultsRecord.own_connection?

    rows = (1..2500).map { |number| "N#{number},Name" }
    import = Arcie::Import.create!(resource: "product", data: "number,name\n#{rows.join("\n")}\n")
    import.start!(test: false)
    import.singleton_class.prepend(StopAfterFirstBatch)

    job = Arcie::ImportJob.new(import, test: false)
    job.job_id = import.job_id
    job.perform_now

    assert_equal 0, Product.count
    assert_equal "draft", import.reload.status
    assert_nil import.error_message
  end
end

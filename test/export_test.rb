require "test_helper"

class ExportTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    Product.create!(name: "Phone", number: "P1")
  end

  test "writes the export in the background" do
    export = Arcie::Rails.exports.create!(resource: "product")

    assert export.start!
    assert_enqueued_jobs 1, only: Arcie::ExportJob
    perform_enqueued_jobs
    export.reload

    assert_equal "exported", export.status
    assert_equal Product.count, export.records_count
    assert_equal Product.count, export.processed_count
    assert_equal Product.count, export.rows_count
    assert_equal "name,number,price_cents\nPhone,P1,\n", export.file.download
    assert_match(/\Aproduct-\d{8}-\d{6}\.csv\z/, export.file.filename.to_s)
  end

  test "an empty table exports its header" do
    Product.delete_all
    export = Arcie::Rails.exports.create!(resource: "product")

    export.start!
    perform_enqueued_jobs
    export.reload

    assert_equal "exported", export.status
    assert_equal "name,number,price_cents\n", export.file.download
    assert_equal 0, export.records_count
  end

  test "a failing export records its error" do
    export = Arcie::Rails.exports.create!(resource: "product")
    export.start!

    failing = Module.new { def export(*) = raise("boom") }
    Arcie::Importer.prepend(failing)
    begin
      assert_raises(RuntimeError) { perform_enqueued_jobs }
    ensure
      failing.send(:remove_method, :export)
    end

    export.reload
    assert_equal "export_failed", export.status
    assert_equal "RuntimeError: boom", export.error_message
  end

  test "a job for a deleted export does nothing" do
    export = Arcie::Rails.exports.create!(resource: "product")
    export.start!
    export.destroy

    assert_nothing_raised { perform_enqueued_jobs }
  end

  test "an export deleted while it is written ends its job quietly" do
    export = Arcie::Rails.exports.create!(resource: "product")
    export.start!
    deleting = Module.new do
      def export(*)
        super.tap { Arcie::Export.delete_all }
      end
    end
    attachments = ActiveStorage::Attachment.count
    Arcie::Importer.prepend(deleting)
    begin
      assert_nothing_raised { perform_enqueued_jobs }
    ensure
      deleting.send(:remove_method, :export)
    end

    assert_equal 0, Arcie::Export.count
    assert_equal attachments, ActiveStorage::Attachment.count
  end

  test "a stale job is skipped" do
    export = Arcie::Rails.exports.create!(resource: "product")
    export.start!
    export.update_columns(job_id: "another")

    perform_enqueued_jobs

    assert_equal "exporting", export.reload.status
    refute export.file.attached?
  end

  test "exports are scoped to the current owner" do
    account = Account.create!(name: "Mine")
    other = Arcie::Export.create!(resource: "product", owner: Account.create!(name: "Other"))
    Arcie::Rails.current_owner = -> { account }
    mine = Arcie::Rails.exports.create!(resource: "product")

    assert_equal account, mine.owner
    assert_equal [mine], Arcie::Rails.exports.to_a
    refute_includes Arcie::Rails.exports, other
  ensure
    Arcie::Rails.current_owner = nil
  end
end

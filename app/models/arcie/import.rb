module Arcie
  # An uploaded CSV file for one importer of a model, with the outcome of its last
  # test import or import.
  #
  # The CSV is the import's +file+ (Active Storage), in UTF-8, so it can be edited and run
  # again until every row imports. A run reads it from a temp file, a row at a time. The
  # outcome of each row is stored in {Arcie::RowResult}s, and the file with them in +results+.
  class Import < ApplicationRecord
    RUNNING_STATUSES = %w[testing importing exporting].freeze
    # An import made from the current data is +exporting+ while its file is written, and +export_failed+
    # when that went wrong: it has no file in either
    STATUSES = (%w[draft test_passed test_failed imported import_failed export_failed] + RUNNING_STATUSES).freeze

    # Raised in a running import that was stopped with {#stop!}
    class Stopped < StandardError; end

    belongs_to :user, class_name: Arcie::Rails.user_class, optional: true if Arcie::Rails.user_class
    belongs_to :owner, polymorphic: true, optional: true
    # The record the import goes into, for an importer that imports into one (see Definition#target?)
    belongs_to :target, polymorphic: true, optional: true
    # The sheet's column of each row's result from the last run
    RESULT_COLUMN = {key: "result", label: "Result", type: :text, readonly: true, frozen: true}.freeze

    has_many :row_results, class_name: "Arcie::RowResult", dependent: :delete_all
    has_one_attached :file
    has_one_attached :results

    validates :resource, presence: true
    validate { errors.add(:file, :blank) unless file.attached? || status.in?(%w[exporting export_failed]) }
    validates :status, inclusion: {in: STATUSES}
    validate :resource_is_importable
    validate :target_fits_importer, on: :create

    scope :recent, -> { order(created_at: :desc, id: :desc) }

    # Whether the run tells Arcie::Rails.on_progress how it goes, as a run in a job does
    attr_accessor :report_progress

    # @return [Arcie::Rails::Definition] The importer this CSV is imported with
    def importable
      Arcie::Rails.importable(resource)
    end

    # @return [Arcie::Importer] The importer of this import's resource, built in its target's scope
    #   when it has one
    def importer
      importable.importer(target: target)
    end

    # Takes an uploaded CSV file, converted to UTF-8 a line at a time.
    #
    # @param upload [ActionDispatch::Http::UploadedFile, #read] The uploaded file
    def upload=(upload)
      self.filename = upload.original_filename if upload.respond_to?(:original_filename)
      attach_csv(Arcie::Rails::CsvTable.normalize_file(upload.respond_to?(:tempfile) ? upload.tempfile : upload))
    end

    # Takes CSV text as the import's file, as a table's that was edited, or a sample.
    #
    # @param csv [String] CSV text
    def data=(csv)
      attach_csv(StringIO.new(Arcie::Rails::CsvTable.normalize(csv.to_s)))
    end

    # Takes a CSV file as the import's file.
    #
    # @param io [IO] UTF-8 CSV, kept open until the import is saved
    def attach_csv(io)
      self.rows_count = Arcie::Rails::CsvTable.count_rows(io)
      self.file = {io: io, filename: filename.presence || "#{resource}.csv", content_type: "text/csv"}
    end

    # @return [String, nil] The import's CSV text, for one small enough to edit
    def data
      open_file(&:read) if file.attached?
    end

    # Reads the import's file from a temp file, so it's downloaded before reading it
    # rather than read from storage while the rows are imported. A file attached in a
    # transaction that is still open is only uploaded once it commits: it's read from
    # where it was attached from.
    #
    # @yieldparam io [IO] The CSV, in UTF-8
    def open_file
      pending = attachment_changes["file"]&.attachable
      if pending.is_a?(Hash)
        pending[:io].rewind
        yield pending[:io].tap { |io| io.set_encoding(Encoding::UTF_8) if io.respond_to?(:set_encoding) }
      else
        file.open { |io| yield io.tap { io.set_encoding(Encoding::UTF_8) } }
      end
    ensure
      pending[:io].rewind if pending.is_a?(Hash)
    end

    # @return [Boolean] whether the import is small enough to edit as a table, see {Arcie::Rails.editable_rows}
    def editable?
      file.attached? && rows_count.to_i <= Arcie::Rails.editable_rows
    end

    # Applies the sheet's changes to the CSV, a row at a time, so a large file is never in
    # memory as a whole: the columns as they are now (each the index of the column it was, or
    # nil for a new one), the rows edited (by row number, their values in the new columns), the
    # rows removed and the rows added, each after the row it follows. Earlier results are
    # discarded, since their row numbers no longer apply.
    #
    # @param headers [Array<String>] The columns' headers, in their new order
    # @param columns [Array<Integer, nil>] Per column, the 0-based index it had, nil for a new one
    # @param changed [Hash{Integer=>Array<String, nil>}] Edited rows by 1-based row number
    # @param removed [Array<Integer>] Removed rows' 1-based numbers
    # @param added [Array<Hash>] New rows: +after+ is a row's number, an added row's +id+ or nil for
    #   the start; +values+ are the row's values; +id+ (optional) names the row for those after it.
    #   A row after a removed row goes where that row was, one after an unknown id at the end.
    # @return [Boolean] whether the record was saved
    def update_rows(headers:, columns:, changed: {}, removed: [], added: [])
      headers = headers.map(&:to_s)
      removed = removed.to_set
      row = ->(values) { Array.new(headers.size) { |index| values[index].to_s.presence } }

      # The added rows by what they follow: a row's number, or an added row's id (nil is the start)
      following = Hash.new { |hash, key| hash[key] = [] }
      known = Set.new
      added.each { |new_row| known << new_row[:id] if new_row[:id] }
      at_end = []
      added.each do |new_row|
        after = new_row[:after]
        after = after.to_s.match?(/\A\d+\z/) ? after.to_i : after
        # Rows after a number are only placed for a number that is in the file, found as it's read
        (after.nil? || after.is_a?(Integer) || known.include?(after)) ? following[after] << new_row : at_end << new_row
      end

      csv = Tempfile.new(["arcie", ".csv"], encoding: Encoding::UTF_8)
      out = CSV.new(csv)
      out << headers
      # The rows after a key, each followed by its own, with a stack: a chain of added rows (a
      # pasted block) is as long as the block
      write_added = lambda do |key|
        stack = following.delete(key)&.reverse || []
        until stack.empty?
          new_row = stack.pop
          out << row.call(new_row[:values])
          stack.concat(following.delete(new_row[:id]).reverse) if new_row[:id] && following.key?(new_row[:id])
        end
      end
      write_added.call(nil)
      open_file do |io|
        _headers, rows = Arcie::Rails::CsvTable.read(io)
        rows.each do |fields, number|
          out << row.call(changed[number] || columns.map { |index| fields[index] if index }) unless removed.include?(number)
          write_added.call(number)
        end
      end
      # Rows after an unknown id go at the end, with the rows after them; what's left (after a
      # row number the file doesn't have, or in a loop) goes last
      at_end.each do |new_row|
        out << row.call(new_row[:values])
        write_added.call(new_row[:id]) if new_row[:id]
      end
      following.values.flatten.each { |new_row| out << row.call(new_row[:values]) }
      csv.rewind
      attach_csv(csv)
      reset_results
      save
    end

    # The columns of the import's sheet, as Mensa::Sheet::Column takes them: the last run's
    # result first, when there is one, then a column per header of the file.
    #
    # @param with_result [Boolean] Whether the result column is first (by default when the import ran)
    # @return [Array<Hash>] Column hashes
    def sheet_columns(with_result: ran?)
      return [] unless file.attached?

      columns = open_file { |io| Arcie::Rails::CsvTable.read(io).first }.each_with_index.map do |header, index|
        {key: "f__#{index}", label: header, type: :text, extra: true}
      end
      with_result ? [RESULT_COLUMN] + columns : columns
    end

    # Writes the import as the sheet's rows, as JSON lines, to +out+ (+<<+), a line at a time so
    # the sheet shows the first rows while the rest are read: +{"total": N}+, then lines of
    # +{"rows": [[id, ...values]], "errors": {id: {key: message}}}+, the first 100 rows and then
    # 1,000 to a line. A row's id is its number in the file, as a string, its values those of
    # {#sheet_columns} in order (nil for an empty one, or a result for a row the run didn't
    # reach), and its errors the last run's, by column key, or as +_row+ for those on no column;
    # a line's +errors+ are those of its rows, and left out when there are none. Each line ends
    # with a newline and is one +<<+. Neither the file nor the results are in memory as a whole,
    # so a large import takes no more memory than a small one.
    #
    # @param out [#<<] Where to write the lines, as a response's stream
    # @param with_result [Boolean] Whether each row starts with its result, as the page's
    #   columns do: the page decided when it was shown, a run may have started or ended since
    # @return [void]
    def write_sheet_lines(out, with_result: ran?)
      importer = self.importer
      keys = {}
      open_file do |io|
        headers, rows = Arcie::Rails::CsvTable.read(io)
        headers.each_with_index { |header, index| keys[importer.column_for(header).to_s] ||= "f__#{index}" }
        out << "#{{total: rows_count.to_i}.to_json}\n"
        slice = []
        size = 100
        rows.each do |fields, number|
          slice << [fields, number]
          next if slice.size < size

          write_sheet_line(out, slice, headers, keys, with_result)
          slice = []
          size = 1000
        end
        write_sheet_line(out, slice, headers, keys, with_result) if slice.any?
      end
    end

    # Runs a test import or the import in the background, with {Arcie::ImportJob}.
    #
    # @param test [Boolean] whether to run a test import
    # @return [Boolean] false when a test import or import is already running
    def start!(test:)
      return false if running? || !file.attached?

      job = ImportJob.new(self, test: test)
      update!(status: test ? "testing" : "importing", processed_count: 0, error_message: nil,
        job_id: job.job_id, heartbeat_at: Time.current)
      job.enqueue
      true
    end

    # Makes a new import of the importer's current data, with {Arcie::ExportJob} writing its
    # file in the background, so a large table doesn't hold up the request. Until it's done the
    # import is +exporting+, with no file; {#rows_count} is the number of records to write.
    #
    # @return [true]
    def start_export!
      job = ExportJob.new(self)
      self.status = "exporting"
      self.processed_count = 0
      self.error_message = nil
      self.job_id = job.job_id
      self.heartbeat_at = Time.current
      self.rows_count = importer.scope_or_model.count
      save!
      job.enqueue
      true
    end

    # Writes the importer's export to a temp file, a batch of records at a time, and takes it
    # as the import's file, which is then a draft. Called by the job.
    def write_export!
      csv = Tempfile.new(["arcie-export", ".csv"], encoding: Encoding::UTF_8)
      importer.export(csv) do |written|
        update_columns(processed_count: written, heartbeat_at: Time.current)
        broadcast_progress_throttled(written)
      end
      csv.rewind
      # Deleted while it was written: nothing to attach the file to
      return unless self.class.exists?(id)

      attach_csv(csv)
      self.status = "draft"
      save!
    ensure
      csv&.close!
    end

    # Stops a running test import or import, and returns it to draft. A job that is
    # still running notices at its next batch of rows and rolls back, a job whose
    # worker stopped won't run again. An export has no rows to roll back, and is deleted instead.
    #
    # @return [Boolean] false when nothing is running, or it's an export
    def stop!
      return false if !running? || exporting?

      self.job_id = nil
      reset_results
      save!
      broadcast_finished
      true
    end

    def running?
      status.in?(RUNNING_STATUSES)
    end

    # @return [Boolean] whether the import's file is being written from the current data
    def exporting?
      status == "exporting"
    end

    # @return [Boolean] whether the export of the import's file failed, so it has none
    def export_failed?
      status == "export_failed"
    end

    # @return [Boolean] whether a running import made no progress for {Arcie::Rails.stalled_after}
    #   seconds, as when its worker stopped or no worker picked it up
    def stalled?
      running? && stalled_in.zero?
    end

    # @return [Numeric] Seconds until a running import counts as stalled
    def stalled_in
      [(heartbeat_at || updated_at) + Arcie::Rails.stalled_after - Time.current, 0].max
    end

    # Shows the progress on open pages of this import, with Turbo Streams.
    #
    # @param processed [Integer] Number of rows done
    def broadcast_progress(processed)
      return unless Arcie::Rails.turbo_streams?

      Turbo::StreamsChannel.broadcast_replace_to(self, target: ActionView::RecordIdentifier.dom_id(self, :progress),
        partial: "arcie/imports/progress", locals: {import: self, processed: processed})
    end

    # Shows the progress at most every {Arcie::RowResult::Writer::BROADCAST_INTERVAL} seconds
    def broadcast_progress_throttled(processed)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return if @broadcast_at && now - @broadcast_at < RowResult::Writer::BROADCAST_INTERVAL

      @broadcast_at = now
      broadcast_progress(processed)
    end

    # Reloads open pages of this import once a test import or import is done.
    def broadcast_finished
      Turbo::StreamsChannel.broadcast_refresh_to(self) if Arcie::Rails.turbo_streams?
    end

    # Tests a file of at most {Arcie::Rails.inline_test_rows} rows right away, a larger one
    # in the background.
    #
    # @return [Boolean] false when a test import or import is already running
    def test_soon!
      return false if running? || !file.attached?
      return start!(test: true) if rows_count.to_i > Arcie::Rails.inline_test_rows

      # Testing, as in a job, so its progress shows as such meanwhile
      update!(status: "testing", processed_count: 0, error_message: nil, heartbeat_at: Time.current)
      test!
      true
    end

    # Runs the import inside a transaction that is always rolled back.
    #
    # Rows are imported in order, exactly as a real import would, so a later row
    # sees the records an earlier row would have created.
    #
    # @return [Boolean] true when every row would import
    def test!
      run(test: true)
      # Before it's done, so it shows with its results
      attach_results
      update!(status: passed? ? "test_passed" : "test_failed", tested_at: Time.current)
      passed?
    end

    # Imports the CSV. Rows failing validation are skipped and reported, any other
    # error rolls back the whole import. Then the importable's +after_import+ is
    # called with the records the import inserted and updated, see {#after_import}.
    #
    # @return [Boolean] true when every row imported
    def import!
      run(test: false)
      attach_results
      update!(status: passed? ? "imported" : "import_failed", imported_at: (Time.current if imported_count.to_i.positive?))
      after_import
      passed?
    end

    # Builds a new draft import with only the rows that failed in the last run.
    #
    # @return [Arcie::Import] unsaved import
    def failed_rows_import
      raise ActiveRecord::RecordNotFound, "The import has no file" unless file.attached?

      failed = failed_row_numbers.to_set
      csv = Tempfile.new(["arcie", ".csv"], encoding: Encoding::UTF_8)
      open_file do |io|
        headers, rows = Arcie::Rails::CsvTable.read(io)
        out = CSV.new(csv)
        out << headers
        rows.each { |fields, number| out << fields if failed.include?(number) }
      end
      csv.rewind
      self.class.new(resource: resource, owner: owner, target: target, filename: filename).tap { |import| import.attach_csv(csv) }
    end

    # @return [Array<Integer>] 1-based row numbers that failed in the last run
    def failed_row_numbers
      row_results.failed.order(:row_number).pluck(:row_number)
    end

    # @return [Hash{Integer=>Hash}] Last run outcome per row: +"id"+ and +"errors"+
    def results_by_row
      row_results.order(:row_number).to_h { |result| [result.row_number, result.to_result] }
    end

    # Attaches the file with the outcome of each row of the last run in a column after the
    # others as +results+: "Inserted" or "Updated", or what was wrong with it. The file and
    # the results are read a batch of rows at a time.
    def attach_results
      csv = Tempfile.new(["arcie-results", ".csv"], encoding: Encoding::UTF_8)
      open_file do |io|
        headers, rows = Arcie::Rails::CsvTable.read(io)
        out = CSV.new(csv)
        out << headers + ["Result"]
        rows.each_slice(1000) do |slice|
          results = row_results.where(row_number: slice.first.last..slice.last.last).index_by(&:row_number)
          slice.each { |fields, number| out << fields + [result_text(results[number])] }
        end
      end
      csv.rewind
      # Kept open: a transaction that is still open uploads it once it commits
      results.attach(io: csv, filename: label.sub(/(\.csv)?\z/i, "-results.csv"), content_type: "text/csv")
    end

    # @return [Integer, nil] Row number the last run stopped at, when a row raised an error
    def stopped_at_row
      error_message.to_s[/\ARow (\d+):/, 1]&.to_i
    end

    def passed?
      error_message.blank? && failed_count.to_i.zero? && !imported_count.nil?
    end

    def ran?
      !running? && !export_failed? && (!imported_count.nil? || error_message.present?)
    end

    def label
      filename.presence || "Import ##{id}"
    end

    # @return [String, nil] Name of the user who created the import
    def user_name
      return unless respond_to?(:user) && user

      user.try(:name).presence ||
        [user.try(:first_name), user.try(:last_name)].compact_blank.join(" ").presence ||
        user.try(:email).presence ||
        user.to_param
    end

    # @param result [Arcie::RowResult, nil]
    # @return [String] The outcome of a row: "Inserted" or "Updated", or what was wrong with it
    def result_text(result)
      return "" unless result

      if result.messages
        result.messages.flat_map { |attribute, messages| message_text(attribute, messages) }.join("; ")
      elsif result.record_id
        result.inserted ? "Inserted" : "Updated"
      else
        ""
      end
    end

    private

    # A row's errors by the key of the column they are on; those on no column, and on base,
    # in +_row+, as {#result_text} words them.
    def sheet_errors(messages, keys)
      errors = {}
      row = []
      messages.each do |attribute, texts|
        key = keys[attribute.to_s] || keys["#{attribute}_id"]
        if key
          errors[key] = texts.join(", ")
        else
          row << message_text(attribute, texts)
        end
      end
      errors["_row"] = row.join("; ") if row.any?
      errors
    end

    # One line of the sheet's rows: slice's rows ([fields, number]), with the results and so the
    # errors of just those
    def write_sheet_line(out, slice, headers, keys, with_result)
      loaded = row_results.where(row_number: slice.first.last..slice.last.last).to_a
      results = loaded.index_by(&:row_number)
      rows = slice.map do |fields, number|
        values = Array.new(headers.size) { |column| fields[column].presence }
        values.unshift(results[number] && result_text(results[number])) if with_result
        [number.to_s, *values]
      end
      line = {rows: rows}
      errors = loaded.reject { |result| result.messages.nil? }.to_h { |result| [result.row_number.to_s, sheet_errors(result.messages, keys)] }
      line[:errors] = errors if errors.any?
      out << "#{line.to_json}\n"
    end

    def message_text(attribute, messages)
      # Errors on base are full sentences
      (attribute.to_s == "base") ? messages : messages.map { |message| "#{attribute.to_s.delete_suffix("_id").humanize} #{message}" }
    end

    def run(test:)
      importer = self.importer
      clear_results
      writer = RowResult::Writer.new(self)

      # Downloaded before the import's transaction, and read from the temp file
      open_file do |io|
        importable.model.transaction(requires_new: true) do
          # Results are written while the rows are imported, not kept in memory
          importer.import(io) { |row_number, result| writer.add(row_number, result) }
          # Before committing, so an import stopped meanwhile rolls back
          writer.finish
          raise ActiveRecord::Rollback if test
        end
      end
      writer.write_kept

      self.imported_count = importer.imported_count
      self.failed_count = importer.failed_count
      self.processed_count = imported_count + failed_count
    rescue ActiveRecord::RecordNotFound, Stopped
      writer&.discard
      raise
    rescue => e
      writer&.finish
      writer&.write_kept
      # Everything was rolled back, so only the row errors still apply
      row_results.where(messages: nil).delete_all
      row_results.update_all(record_id: nil)
      self.imported_count = 0
      self.failed_count = importer&.failed_count.to_i
      if e.is_a?(Arcie::RowError)
        # Report the error on the row that stopped the import, so the editor shows it there
        messages = importer.result.dig(e.row_number, :errors).to_h.merge(base: ["#{e.cause.class}: #{e.cause.message}"])
        # MySQL and MariaDB have no conflict target, the row's is the table's only other unique key
        RowResult.upsert({import_id: id, row_number: e.row_number, record_id: nil, messages: messages},
          unique_by: ([:import_id, :row_number] if RowResult.connection.supports_insert_conflict_target?))
        self.failed_count += 1
        self.processed_count = e.row_number
        self.error_message = e.message
      else
        self.error_message = "#{e.class}: #{e.message}"
      end
    end

    # Calls the importable's +after_import+ with the ids of the records the import inserted
    # and of those it updated, once it's committed. Not for a test import, or an import that
    # was rolled back, which imported nothing.
    def after_import
      return unless importable.after_import && imported_count.to_i.positive?

      ids = row_results.where.not(record_id: nil).pluck(:record_id, :inserted)
      inserted, updated = ids.partition(&:last).map { |pairs| pairs.map(&:first) }
      importable.call_after_import(inserted: inserted, updated: updated, target: target)
    end

    def reset_results
      self.status = "draft"
      clear_results
    end

    # Clears the outcome of the last run, keeping the status
    def clear_results
      self.imported_count = nil
      self.failed_count = nil
      self.processed_count = nil
      self.error_message = nil
      row_results.delete_all if persisted?
      # Removed with the next save: purging it now would touch the import in a transaction of
      # its own, which uploads a file attached meanwhile without attaching it
      self.results = nil if results.attached?
    end

    def target_fits_importer
      return if resource.blank?

      definition = importable
      if !definition.target?
        errors.add(:target, :present) if target
      elsif target.nil?
        errors.add(:target, :blank)
      elsif !target.is_a?(definition.target_class)
        errors.add(:target, :invalid)
      end
    rescue ActiveRecord::RecordNotFound
      nil
    end

    def resource_is_importable
      importable if resource.present?
    rescue ActiveRecord::RecordNotFound
      errors.add(:resource, "is not importable")
    end
  end
end

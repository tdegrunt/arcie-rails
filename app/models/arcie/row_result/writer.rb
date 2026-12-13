module Arcie
  class RowResult
    # Writes the results of a running import in batches, and the number of rows
    # done so far, so memory use doesn't grow with the size of the file.
    #
    # Where the results share the import's connection (SQLite, see {ResultsRecord}), they'd be
    # rolled back with a test import: there they're kept in a temp file meanwhile, and written
    # by {#write_kept} once the import's transaction is over.
    class Writer
      BATCH_SIZE = 1000
      # Seconds between progress updates on open import pages
      BROADCAST_INTERVAL = 0.5

      # @param import [Arcie::Import]
      def initialize(import)
        @import = import
        @rows = []
        @processed = 0
        @reported_percent = 0
        @kept = Tempfile.new(["arcie-results", ".jsonl"], encoding: Encoding::UTF_8) unless ResultsRecord.own_connection?
      end

      # @param row_number [Integer] CSV data row number
      # @param result [Hash] The row's outcome from {Arcie::Importer#import}
      def add(row_number, result)
        @rows << {import_id: @import.id, row_number: row_number, record_id: result[:id]&.to_s, inserted: result[:inserted], messages: result[:errors]}
        @processed += 1
        flush if @rows.size >= BATCH_SIZE
      end

      # Writes the remaining results.
      def finish
        flush
      end

      # Writes the results kept in the temp file, where the results share the import's
      # connection, once its transaction is over. Does nothing elsewhere.
      def write_kept
        return unless @kept

        @kept.rewind
        @kept.each_line.each_slice(BATCH_SIZE) { |lines| RowResult.insert_all(lines.map { |line| JSON.parse(line) }) }
      ensure
        discard
      end

      # Removes the results kept in the temp file, unwritten, as for an import that was stopped
      def discard
        @kept&.close!
        @kept = nil
      end

      private

      # @raise [Arcie::Import::Stopped] when the import was stopped, or started again by another job
      def flush
        @import.heartbeat_at = Time.current
        job = @import.job_id ? ["job_id = ?", @import.job_id] : ["job_id IS NULL"]
        # An import the results connection can't see isn't updated: MySQL and MariaDB would wait
        # for the transaction that wrote it, where PostgreSQL updates no row
        if import_visible?
          updated = RowResult.connection.exec_update(RowResult.sanitize_sql([
            "UPDATE #{Import.quoted_table_name} SET processed_count = ?, heartbeat_at = ? WHERE id = ? AND #{job[0]}",
            @processed, @import.heartbeat_at, @import.id, *job[1..]
          ]))
          raise Import::Stopped if updated.zero? && import_visible?
        end

        if @kept
          @rows.each { |row| @kept.puts(row.to_json) }
        elsif @rows.any?
          RowResult.insert_all(@rows)
        end
        @rows = []
        broadcast_progress
        report_progress
      end

      # An import created in a transaction that is still open, as in tests, can't be
      # seen from the results connection, and can't be stopped
      def import_visible?
        RowResult.connection.select_value(
          RowResult.sanitize_sql(["SELECT 1 FROM #{Import.quoted_table_name} WHERE id = ?", @import.id])
        ).present?
      end

      # Tells Arcie::Rails.on_progress about a run in a job, once per percent of the rows at most
      def report_progress
        return unless Arcie::Rails.on_progress && @import.report_progress

        percent = @processed * 100 / [@import.rows_count.to_i, 1].max
        return if percent <= @reported_percent

        @reported_percent = percent
        Arcie::Rails.on_progress.call(@import, @processed)
      end

      def broadcast_progress
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        return if @broadcast_at && now - @broadcast_at < BROADCAST_INTERVAL

        @broadcast_at = now
        @import.broadcast_progress(@processed)
      end
    end
  end
end

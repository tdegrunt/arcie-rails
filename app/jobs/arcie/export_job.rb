module Arcie
  # Writes the CSV of an export, or of an import's data to edit, in the background, see
  # {Arcie::Export#start!}.
  class ExportJob < Arcie::Rails.parent_job.constantize
    queue_as { Arcie::Rails.queue }

    discard_on ActiveJob::DeserializationError

    # @param record [Arcie::Export, Arcie::Import] Whatever writes its CSV with +write_export!+
    def perform(record)
      # Skip a job that was stopped, or is run again after it finished
      return unless current?(record)

      record.write_export!
    rescue => e
      begin
        record.reload
      rescue ActiveRecord::RecordNotFound
        # Deleted while it was written: nothing to record, nothing to report
        return
      end
      if current?(record)
        record.update_columns(status: "export_failed", error_message: "#{e.class}: #{e.message}")
      end
      raise
    ensure
      record.broadcast_finished
    end

    private

    def current?(record)
      record.running? && record.job_id == job_id
    end
  end
end

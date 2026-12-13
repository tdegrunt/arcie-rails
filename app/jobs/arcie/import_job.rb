module Arcie
  # Runs a test import or an import in the background, see {Arcie::Import#start!}.
  class ImportJob < Arcie::Rails.parent_job.constantize
    queue_as { Arcie::Rails.queue }

    discard_on ActiveJob::DeserializationError

    # @param import [Arcie::Import]
    # @param test [Boolean] whether to run a test import
    def perform(import, test:)
      # Skip a job that was stopped, or is run again after it finished
      return unless current?(import)

      if import.importable.target? && import.target.nil?
        # The target was deleted after the import was made
        import.update_columns(status: test ? "test_failed" : "import_failed", error_message: "The record this import goes into no longer exists")
        return
      end

      import.update_columns(heartbeat_at: Time.current)
      import.report_progress = true
      Arcie::Rails.on_progress&.call(import, 0)
      test ? import.test! : import.import!
      Arcie::Rails.after_run&.call(import)
    rescue Import::Stopped
      # Rolled back, the import is a draft again
    rescue => e
      # Errors while importing are recorded by the import, this is anything else
      if current?(import.reload)
        import.update_columns(status: test ? "test_failed" : "import_failed", error_message: "#{e.class}: #{e.message}")
      end
      raise
    ensure
      import.broadcast_finished
    end

    private

    def current?(import)
      import.running? && import.job_id == job_id
    end
  end
end

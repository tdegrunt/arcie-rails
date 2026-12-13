module Arcie
  # The CSV of one importer's records, written in the background by {Arcie::ExportJob}.
  #
  # The CSV is the export's +file+ (Active Storage), once it's written.
  class Export < ApplicationRecord
    STATUSES = %w[exporting exported export_failed].freeze

    belongs_to :user, class_name: Arcie::Rails.user_class, optional: true if Arcie::Rails.user_class
    belongs_to :owner, polymorphic: true, optional: true

    has_one_attached :file

    validates :resource, presence: true
    validates :status, inclusion: {in: STATUSES}
    validate :resource_is_importable

    scope :recent, -> { order(created_at: :desc, id: :desc) }

    # @return [Arcie::Rails::Definition] The importer this CSV is exported from
    def importable
      Arcie::Rails.importable(resource)
    end

    # Writes the CSV in the background, with {Arcie::ExportJob}.
    #
    # @return [true]
    def start!
      job = ExportJob.new(self)
      update!(status: "exporting", processed_count: 0, error_message: nil, job_id: job.job_id,
        heartbeat_at: Time.current, records_count: importable.importer.scope_or_model.count)
      job.enqueue
      true
    end

    # Writes the importer's export to a temp file, a batch of records at a time, and
    # attaches it. Called by the job.
    def write_export!
      csv = Tempfile.new(["arcie-export", ".csv"], encoding: Encoding::UTF_8)
      importable.importer.export(csv) do |written|
        update_columns(processed_count: written, heartbeat_at: Time.current)
        broadcast_progress_throttled(written)
      end
      rows = Arcie::Rails::CsvTable.count_rows(csv)
      # Deleted while it was written: nothing to attach the file to
      return unless self.class.exists?(id)

      file.attach(io: csv, filename: "#{resource}-#{Time.current.strftime("%Y%m%d-%H%M%S")}.csv", content_type: "text/csv")
      update!(rows_count: rows, status: "exported")
    ensure
      csv&.close!
    end

    def running?
      status == "exporting"
    end

    # @return [Boolean] whether a running export made no progress for {Arcie::Rails.stalled_after}
    #   seconds, as when its worker stopped or no worker picked it up
    def stalled?
      running? && stalled_in.zero?
    end

    # @return [Numeric] Seconds until a running export counts as stalled
    def stalled_in
      [(heartbeat_at || updated_at) + Arcie::Rails.stalled_after - Time.current, 0].max
    end

    # Shows the progress on open pages of this export, with Turbo Streams.
    #
    # @param processed [Integer] Number of records written
    def broadcast_progress(processed)
      return unless Arcie::Rails.turbo_streams?

      Turbo::StreamsChannel.broadcast_replace_to(self, target: ActionView::RecordIdentifier.dom_id(self, :progress),
        partial: "arcie/exports/progress", locals: {export: self, processed: processed})
    end

    # Shows the progress at most every {Arcie::RowResult::Writer::BROADCAST_INTERVAL} seconds
    def broadcast_progress_throttled(processed)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return if @broadcast_at && now - @broadcast_at < RowResult::Writer::BROADCAST_INTERVAL

      @broadcast_at = now
      broadcast_progress(processed)
    end

    # Reloads open pages of this export once it's written.
    def broadcast_finished
      Turbo::StreamsChannel.broadcast_refresh_to(self) if Arcie::Rails.turbo_streams?
    end

    # @return [String, nil] Name of the user who started the export
    def user_name
      return unless respond_to?(:user) && user

      user.try(:name).presence ||
        [user.try(:first_name), user.try(:last_name)].compact_blank.join(" ").presence ||
        user.try(:email).presence ||
        user.to_param
    end

    # @return [String] What was exported and when
    def label
      "#{Arcie::Rails.importables[resource]&.label || resource} #{I18n.l(created_at, format: :short)}"
    end

    private

    def resource_is_importable
      errors.add(:resource, "imports into a record, so it isn't exported on its own") if resource.present? && importable.target?
    rescue ActiveRecord::RecordNotFound
      errors.add(:resource, "is not importable")
    end
  end
end

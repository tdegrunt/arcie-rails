module Arcie
  class ImportsController < ApplicationController
    before_action :set_import, except: [:index, :new, :create]
    before_action :ensure_has_file, only: [:update, :dry_run, :perform, :retry_failed]
    before_action :ensure_not_running, only: [:update, :dry_run, :perform, :retry_failed]

    def index
    end

    def new
      @import = Arcie::Rails.imports.new(resource: params[:resource])
      @import.target = find_target(definition_of(@import.resource))
      # The earlier imports of the importer asked for (of the target), as to show them beside the upload
      if @import.resource.present?
        @recent_imports = Arcie::Rails.imports.where(resource: @import.resource, target: @import.target).recent.limit(Arcie::Rails.recent_imports_limit)
      end

      respond_to do |format|
        format.html
        # The importer's sample, a header with its columns' headers
        format.csv { send_data @import.importer.sample.read, filename: "#{@import.resource}.csv", type: :csv }
      end
    end

    # Creates an import from an uploaded file, or from a model's sample header
    # (+template=1+) or current data (+export=1+) to edit in the table, or from the
    # file of an export that was made (+export_id+).
    def create
      @import = Arcie::Rails.imports.new(resource: params.dig(:import, :resource))
      @import.target = find_target(definition_of(@import.resource))
      assign_user(@import)
      file = params.dig(:import, :file)

      if file.respond_to?(:read)
        @import.upload = file
      elsif params[:export_id]
        export = Arcie::Rails.exports.find(params[:export_id])
        raise ActiveRecord::RecordNotFound unless export.file.attached?

        # Of the export's table, whatever resource was asked for
        @import.resource = export.resource
        # The import keeps the blob when the export is deleted
        @import.filename = export.file.filename.to_s
        @import.rows_count = export.rows_count
        @import.file.attach(export.file.blob)
      elsif params[:template] || params[:export]
        @import.filename = "#{@import.resource}.csv"
        if params[:export]
          # Its file is written in the background, and the import opens at once
          exporting = true
        else
          @import.data = @import.importer.sample.read
        end
      end

      if exporting ? @import.start_export! : @import.save
        # An uploaded file to be tested at once, as from a dialog; a template is filled in first
        @import.test_soon! if params[:test] && file.respond_to?(:read)
        redirect_to import_path(@import)
      else
        flash.now[:alert] = @import.errors.full_messages.to_sentence
        render :new, status: 422
      end
    end

    def show
      respond_to do |format|
        format.html
        format.json { @import.editable? ? stream_sheet_json : head(:unprocessable_content) }
        format.csv do
          # The file as it was imported, or with each row's outcome after it (results=1), from storage
          attachment = params[:results] ? @import.results : @import.file
          raise ActiveRecord::RecordNotFound unless attachment.attached?

          redirect_to main_app.rails_blob_path(attachment, disposition: "attachment"), allow_other_host: true
        end
      end
    end

    # Saves the sheet's changes, as the form submits them: +import[sheet]+ (Mensa's changes
    # document, see {Mensa::Sheet.parse_changes}), +checksum+ (of the file as the page had it)
    # and +test+ (to test the import after saving). Answers JSON for the page's script. The
    # file is checked again and written with the import locked: another save, or a run, that
    # started meanwhile is waited for and then refused.
    def update
      return render json: {errors: ["This import is too large to edit here"]}, status: 422 unless @import.editable?
      stale = stale_message
      return render json: {errors: [stale]}, status: :conflict if stale

      changes = parse_sheet_changes
      return unless changes

      ids = changes.changed.keys + changes.removed
      return render json: {errors: ["Rows are numbered, not #{ids.find { |id| !id.match?(/\A\d+\z/) }}"]}, status: 422 unless ids.all? { |id| id.match?(/\A\d+\z/) }

      columns = changes.columns.reject { |column| column.key == "result" }
      headers = columns.map(&:label)
      indexes = columns.map { |column| column.key[/\Af__(\d+)\z/, 1]&.to_i }
      row = ->(values) { columns.map { |column| values[column.key] } }

      saved = @import.with_lock do
        stale = stale_message
        stale.nil? && @import.update_rows(
          headers: headers,
          columns: indexes,
          changed: changes.changed.to_h { |id, values| [id.to_i, row.call(values)] },
          removed: changes.removed.map(&:to_i),
          added: changes.added.map { |added| {id: added["id"], after: added["after"], values: row.call(added)} }
        )
      end
      return render json: {errors: [stale]}, status: :conflict if stale

      if saved
        @import.test_soon! if params[:test].present?
        render json: {location: import_path(@import)}
      else
        render json: {errors: @import.errors.full_messages}, status: 422
      end
    end

    # The state of a running import, checked once by the page when it starts following it
    def progress
      render json: {running: @import.running?, processed_count: @import.processed_count.to_i}
    end

    def dry_run
      @import.test_soon!
      redirect_to import_path(@import)
    end

    def perform
      @import.start!(test: false)
      redirect_to import_path(@import)
    end

    def stop
      kind = (@import.status == "testing") ? "test import" : "import"
      if @import.stop!
        redirect_to import_path(@import), notice: "Stopped the #{kind}, nothing was imported"
      else
        redirect_to import_path(@import)
      end
    rescue ActiveRecord::StatementTimeout
      # SQLite has one writer at a time: a running import's transaction holds it until the run is done
      redirect_to import_path(@import), alert: "The #{kind} is still running, the database can't stop it meanwhile"
    end

    def retry_failed
      retry_import = @import.failed_rows_import
      assign_user(retry_import)
      retry_import.save!
      redirect_to import_path(retry_import), notice: "Created a new import with the #{@import.failed_row_numbers.size} failed rows"
    end

    def destroy
      @import.destroy!
      redirect_to imports_path, notice: "Import deleted"
    end

    private

    def assign_user(import)
      import.user = current_arcie_user if import.respond_to?(:user=)
    end

    # The importer with that resource key, nil when there is none
    def definition_of(resource)
      Arcie::Rails.importables[resource.to_s]
    end

    # The record an import of a target importer goes into: the signed GlobalID given (purpose
    # "arcie"), found within the importer's target scope. Not found when there isn't one, it isn't
    # signed for Arcie, is tampered with or expired, is of another class, or isn't in the scope.
    # nil for an importer without a target.
    def find_target(definition)
      return unless definition&.target?

      param = params[:target].presence || params.dig(:import, :target).presence
      sgid = SignedGlobalID.parse(param.to_s, for: "arcie")
      model_class = begin
        sgid&.model_class
      rescue NameError
        # A class that isn't there
        nil
      end
      raise ActiveRecord::RecordNotFound unless model_class && model_class <= definition.target_class

      definition.target_scope.call.find(sgid.model_id)
    end

    # An import with a target is found only while that target is in its importer's target scope:
    # not when it's outside it (another account's), or gone.
    def set_import
      @import = Arcie::Rails.imports.find(params[:id])
      definition = definition_of(@import.resource)
      return unless definition&.target?

      in_scope = @import.target_id.present? && @import.target_type.to_s.safe_constantize.then { |klass| klass && klass <= definition.target_class } &&
        definition.target_scope.call.exists?(id: @import.target_id)
      raise ActiveRecord::RecordNotFound unless in_scope
    end

    # Why the sheet can't be saved over the import as it is now, or nil: a run, or a file that
    # isn't the one the page had (+checksum+)
    def stale_message
      return "This import is still running" if @import.running?

      "This import changed since you opened it, reload it" unless params[:checksum].to_s == @import.file.blob.checksum
    end

    # The submitted changes, or nil after answering that they're invalid. The result column is
    # known when the page had it (the import had run), the file's columns are extra.
    def parse_sheet_changes
      json = params.dig(:import, :sheet).to_s
      submitted = begin
        JSON.parse(json)
      rescue JSON::ParserError
        nil
      end
      keys = (submitted.is_a?(Hash) && submitted["columns"].is_a?(Array)) ? submitted["columns"].filter_map { |column| column["key"] if column.is_a?(Hash) } : []
      known = keys.include?("result") ? [Arcie::Import::RESULT_COLUMN] : []
      changes = Mensa::Sheet.parse_changes(json, columns: known, extra_columns: true, extra_types: [:text])
      return changes if changes.order.nil?

      render json: {errors: ["Rows can't be reordered"]}, status: 422
      nil
    rescue Mensa::Sheet::Invalid => e
      render json: {errors: [e.message]}, status: 422
      nil
    end

    # An import whose export failed has no file to edit or run. One being exported is refused as running.
    def ensure_has_file
      return if @import.file.attached? || @import.running?

      message = "This import has no file: its export failed"
      return render json: {errors: [message]}, status: :conflict if action_name == "update"

      respond_to do |format|
        format.html { redirect_to import_path(@import), alert: message }
        format.json { render json: {errors: [message]}, status: :conflict }
      end
    end

    def ensure_not_running
      return unless @import.running?

      message = "This import is still running"
      # Saving is answered to the page's script, as JSON
      return render json: {errors: [message]}, status: :conflict if action_name == "update"

      respond_to do |format|
        format.html { redirect_to import_path(@import), alert: message }
        format.json { render json: {errors: [message]}, status: :conflict }
      end
    end

    # The sheet's rows as JSON lines, written as they're read (see {Import#write_sheet_lines}), so
    # the response of a large import isn't in memory as a whole, and the sheet shows the first rows at once
    def stream_sheet_json
      # result=1 or 0: whether the page asking has the result column, which a run since may have changed
      with_result = params.key?(:result) ? params[:result] == "1" : @import.ran?
      response.headers["Content-Type"] = "application/x-ndjson; charset=utf-8"
      # Rack::ETag would read the whole body to digest it
      response.headers["Cache-Control"] = "no-cache"
      # nginx would buffer the lines behind it as a proxy, and the sheet get them all at the end
      response.headers["X-Accel-Buffering"] = "no"
      import = @import
      self.response_body = Enumerator.new { |out| import.write_sheet_lines(out, with_result: with_result) }
    end
  end
end

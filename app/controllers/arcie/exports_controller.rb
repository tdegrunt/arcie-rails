module Arcie
  class ExportsController < ApplicationController
    before_action :set_export, only: [:show, :progress, :destroy]

    def index
    end

    # The tables to export
    def new
    end

    # Starts writing a table's CSV in the background
    def create
      @export = Arcie::Rails.exports.new(resource: params.dig(:export, :resource))
      @export.user = current_arcie_user if @export.respond_to?(:user=)

      if @export.save
        @export.start!
        redirect_to export_path(@export)
      else
        redirect_to new_export_path, alert: @export.errors.full_messages.to_sentence
      end
    end

    def show
      respond_to do |format|
        format.html
        format.csv do
          raise ActiveRecord::RecordNotFound unless @export.file.attached?

          redirect_to main_app.rails_blob_path(@export.file, disposition: "attachment"), allow_other_host: true
        end
      end
    end

    # The state of a running export, checked once by the page when it starts following it
    def progress
      render json: {running: @export.running?, processed_count: @export.processed_count.to_i}
    end

    def destroy
      @export.destroy!
      redirect_to exports_path, notice: "Export deleted"
    end

    private

    def set_export
      @export = Arcie::Rails.exports.find(params[:id])
    end
  end
end

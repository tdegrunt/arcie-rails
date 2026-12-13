module Arcie
  class ApplicationController < Arcie::Rails.parent_controller.constantize
    protect_from_forgery with: :exception

    layout -> { (respond_to?(:turbo_frame_request?, true) && turbo_frame_request?) ? "turbo_rails/frame" : Arcie::Rails.layout }

    helper_method :importables, :current_arcie_user

    rescue_from ActiveRecord::RecordNotFound do
      head :not_found
    end

    private

    def current_arcie_user
      instance_exec(&Arcie::Rails.current_user) if Arcie::Rails.current_user && Arcie::Rails.user_class
    end

    # The importers the upload and export pages offer: not those with a target, which can't be built without one.
    def importables
      @importables ||= Arcie::Rails.importables.reject { |_, importable| importable.target? }
    end
  end
end

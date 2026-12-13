require "rails/engine"

module Arcie
  module Rails
    # Mount in config/routes.rb:
    #
    #   mount Arcie::Rails::Engine => "/arcie"
    class Engine < ::Rails::Engine
      isolate_namespace Arcie

      initializer "arcie_rails.active_record" do
        ActiveSupport.on_load(:active_record) do
          include Arcie::Rails::Importable
        end
      end

      # The editor's JS (app/javascript/arcie, imported as "arcie") and CSS (arcie/editor.css), served by Propshaft
      initializer "arcie_rails.assets" do |app|
        app.config.assets.paths << root.join("app/javascript") if app.config.respond_to?(:assets)
      end

      initializer "arcie_rails.importmap", before: "importmap" do |app|
        if app.config.respond_to?(:importmap)
          app.config.importmap.paths << root.join("config/importmap.rb")
          app.config.importmap.cache_sweepers << root.join("app/javascript")
        end
      end
    end
  end
end

require "rails/generators"

module Arcie
  module Generators
    # rails generate arcie:install
    class InstallGenerator < ::Rails::Generators::Base
      source_root File.expand_path("templates", __dir__)

      desc "Copies the arcie_imports and arcie_exports migrations, adds an initializer and mounts the engine"

      def copy_migrations
        rake "arcie:install:migrations"
      end

      def create_initializer
        template "initializer.rb", "config/initializers/arcie.rb"
      end

      def mount_engine
        route %(mount Arcie::Rails::Engine => "/arcie")
      end
    end
  end
end

require "arcie"
require "arcie/rails/version"
require "arcie/rails/definition"
require "arcie/rails/importable"
require "arcie/rails/csv_table"
require "arcie/rails/engine"

module Arcie
  # Rails UI for Arcie: upload, edit, test-import, import and export CSV files
  # for models that declare +arcie_importable+.
  #
  # @example config/initializers/arcie.rb
  #   Arcie::Rails.parent_controller = "Admin::BaseController"
  module Rails
    class << self
      # Controller the engine controllers inherit from, so the host app's
      # authentication and authorization apply. Defaults to "ActionController::Base".
      attr_accessor :parent_controller

      # Layout of the engine's pages. Defaults to "arcie/application", the engine's own;
      # the host's layout, with views of its own (app/views/arcie/imports/...), blends them in.
      # Requests for a Turbo frame, as a dialog, get Turbo's frame layout.
      attr_accessor :layout

      # Files with at most this many rows are tested right away when uploaded or saved
      # for a test, so their results show at once; larger ones are tested in the
      # background. Defaults to 1000, 0 tests every file in the background.
      attr_accessor :inline_test_rows

      # Files with at most this many rows can be edited in the table; a larger one shows its
      # outcome and files only, its failed rows are corrected in a new import of them. Defaults to
      # 500,000: the table is sent and saved a row at a time on the server, so the browser is the limit.
      attr_accessor :editable_rows

      # Called with the import when a test import or import running in the background is done,
      # as to notify its user. Defaults to nil.
      attr_accessor :after_run

      # Called with the import and the number of rows done while a test import or import runs in the
      # background: when it starts, then at most once per percent of its rows, as to show its progress
      # in a notification that is updated, not repeated. Defaults to nil.
      attr_accessor :on_progress

      # Number of imports shown on the recent imports page.
      attr_accessor :recent_imports_limit

      # Active Job queue test imports and imports run on. Defaults to :default.
      attr_accessor :queue

      # Job class Arcie::ImportJob inherits from, as the host app's ApplicationJob, so what
      # it does around a job applies, as carrying Current attributes into it. Defaults to
      # "ActiveJob::Base".
      attr_accessor :parent_job

      # Whether import pages follow a running import with Turbo Streams. Defaults to
      # :auto, which uses them when Turbo is loaded (mensa puts it on the page).
      attr_accessor :turbo_streams

      # Seconds without progress after which a running import is shown as stalled,
      # as when its worker stopped, so it can be stopped. Defaults to 300.
      attr_accessor :stalled_after

      # Model imports are attributed to, or nil to not track users. Defaults to "User".
      attr_accessor :user_class

      # Returns the user creating an import. Defaults to +Current.user+, like mensa.
      attr_accessor :current_user

      # Returns what imports belong to, as the current account (+-> { Current.account }+):
      # imports are created for it, and only its imports are shown. Defaults to nil, every
      # import is shown.
      attr_accessor :current_owner

      # Whether the current user may see the imports table, which mensa serves where the app mounted it, outside the
      # engine's controllers. The table answers it as +readable?+, for the app to ask before mensa serves it.
      # Defaults to anyone.
      attr_accessor :tables_readable

      # Renders the stylesheets and scripts mensa needs into the layout's head,
      # evaluated in the view. Defaults to the Tailwind build and mensa's importmap entry.
      attr_accessor :mensa_head

      def turbo_streams?
        (turbo_streams == :auto) ? !!defined?(::Turbo::StreamsChannel) : turbo_streams
      end

      # The imports of the current owner, see {current_owner}, or all of them.
      #
      # @return [ActiveRecord::Relation]
      def imports
        current_owner ? Arcie::Import.where(owner: current_owner.call) : Arcie::Import.all
      end

      # The exports of the current owner, see {current_owner}, or all of them.
      #
      # @return [ActiveRecord::Relation]
      def exports
        current_owner ? Arcie::Export.where(owner: current_owner.call) : Arcie::Export.all
      end

      # @return [Class, nil] The user model, when users are tracked
      def user_model
        user_class&.safe_constantize
      end

      # SQL selecting the name of an import's (or export's) user, for sorting and filtering in mensa.
      # Uses +name+, +first_name+ and +last_name+, or +email+, whichever the users table has.
      #
      # @param table [String] The table of the records with a +user_id+
      # @return [String, nil] A subquery, or nil when users are not tracked or have no name column
      def user_name_sql(table = "arcie_imports")
        model = user_model
        return unless model&.table_exists?

        columns = model.column_names
        name = if columns.include?("name")
          "users.name"
        elsif columns.include?("first_name") && columns.include?("last_name")
          "concat_ws(' ', users.first_name, users.last_name)"
        elsif columns.include?("email")
          "users.email"
        end
        return unless name

        "(SELECT #{name} FROM #{model.quoted_table_name} users WHERE users.#{model.primary_key} = #{table}.user_id)"
      end

      # Registered importers, keyed by {Definition#key}.
      #
      # Models register their importers when their class body runs, so in an app that
      # does not eager load (development), the models of the app and its engines
      # are loaded on first use.
      #
      # @return [Hash{String=>Definition}] Importers, sorted by label
      def importables
        load_models
        registry.filter_map { |key, (model_name, name)| [key, definition_of(model_name.safe_constantize, name)] }
          .select { |_key, definition| definition }
          .sort_by { |_key, definition| definition.label }
          .to_h
      end

      # Finds an importer by its key, without constantizing user input.
      #
      # @param key [String] Importer key, as returned by {Definition#key}
      # @return [Definition] The importer
      # @raise [ActiveRecord::RecordNotFound] when no importer has that key
      def importable(key)
        importables.fetch(key.to_s) { raise ActiveRecord::RecordNotFound, "Unknown importable #{key.inspect}" }
      end

      # @api private
      def register(definition)
        registry[definition.key] = [definition.model.name, definition.name]
      end

      private

      # The model's importer by that name, if it still declares it (after a reload in development)
      def definition_of(model, name)
        model.arcie_definitions[name] if model.respond_to?(:arcie_definitions)
      end

      def load_models
        app = ::Rails.application if defined?(::Rails.application)
        return if app.nil? || app.config.eager_load

        [app, *::Rails::Engine.subclasses.map(&:instance)].flat_map { |engine| engine.paths["app/models"].existent }.uniq.each do |dir|
          ::Rails.autoloaders.main.eager_load_dir(dir)
        end
      end

      def registry
        @registry ||= {}
      end
    end

    self.parent_controller = "ActionController::Base"
    self.layout = "arcie/application"
    self.inline_test_rows = 1000
    self.editable_rows = 500_000
    self.recent_imports_limit = 50
    self.queue = :default
    self.parent_job = "ActiveJob::Base"
    self.turbo_streams = :auto
    self.stalled_after = 300
    self.user_class = "User"
    self.current_user = -> { ::Current.user if defined?(::Current) && ::Current.respond_to?(:user) }
    self.tables_readable = -> { true }
    self.mensa_head = -> { stylesheet_link_tag("tailwind") + javascript_importmap_tags("mensa") }
  end
end

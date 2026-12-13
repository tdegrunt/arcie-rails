module Arcie
  # Recent imports as a mensa table, rendered with <%= table :arcie_imports %>.
  # Only loaded when the mensa gem is, see Arcie::Rails::Engine.
  class ImportsTable < ::Mensa::Base
    model Arcie::Import

    order created_at: :desc

    column(:filename) do
      filter
    end

    column(:resource) do
      filter do
        collection -> { Arcie::Rails.importables.map { |key, importable| [importable.label, key] } }
      end
      render do
        html { |import| Arcie::Rails.importables[import.resource]&.label || import.resource }
      end
    end

    column(:status) do
      filter do
        collection -> { Arcie::Import::STATUSES.map { |status| [status.humanize, status] } }
      end
      render do
        html { |import| render("arcie/imports/status", import: import) }
      end
    end

    column(:imported_count)
    column(:failed_count)

    # Its attribute, the user's name, is the table's, see #initialize
    column(:user)

    column(:created_at)

    link { |import| Arcie::Rails::Engine.routes.url_helpers.import_path(import) }

    view :default do
      name "All imports"
    end

    view :import_failed do
      name "Failed imports"
      filter :status do
        operator :is
        value "import_failed"
      end
    end

    scope do
      Arcie::Rails.imports
    end

    # The user column selects the user's name, or there is none when users aren't tracked or have no name. That's
    # found in the users table, so here rather than in the class body, which loads without a database too, as when
    # assets are precompiled.
    def initialize(config = {})
      columns = self.class.definition[:columns]
      user_name_sql = Arcie::Rails.user_name_sql
      columns = user_name_sql ? columns.merge(user: columns[:user].merge(attribute: user_name_sql)) : columns.except(:user)
      super({columns: columns}.merge(config.to_h.deep_symbolize_keys))
    end

    # Whether the current user may see the table, see Arcie::Rails.tables_readable
    def readable? = Arcie::Rails.tables_readable.call
  end
end

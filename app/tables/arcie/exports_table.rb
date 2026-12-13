module Arcie
  # Recent exports as a mensa table, rendered with <%= table :arcie_exports %>.
  # Only loaded when the mensa gem is, see Arcie::Rails::Engine.
  class ExportsTable < ::Mensa::Base
    model Arcie::Export

    order created_at: :desc

    column(:resource) do
      filter do
        collection -> { Arcie::Rails.importables.map { |key, importable| [importable.label, key] } }
      end
      render do
        html { |export| Arcie::Rails.importables[export.resource]&.label || export.resource }
      end
    end

    column(:status) do
      filter do
        collection -> { Arcie::Export::STATUSES.map { |status| [status.humanize, status] } }
      end
      render do
        html { |export| render("arcie/exports/status", export: export) }
      end
    end

    column(:records_count)

    # Its attribute, the user's name, is the table's, see #initialize
    column(:user)

    column(:created_at)

    link { |export| Arcie::Rails::Engine.routes.url_helpers.export_path(export) }

    view :default do
      name "All exports"
    end

    scope do
      Arcie::Rails.exports
    end

    # The user column selects the user's name, see Arcie::ImportsTable#initialize
    def initialize(config = {})
      columns = self.class.definition[:columns]
      user_name_sql = Arcie::Rails.user_name_sql("arcie_exports")
      columns = user_name_sql ? columns.merge(user: columns[:user].merge(attribute: user_name_sql)) : columns.except(:user)
      super({columns: columns}.merge(config.to_h.deep_symbolize_keys))
    end

    # Whether the current user may see the table, see Arcie::Rails.tables_readable
    def readable? = Arcie::Rails.tables_readable.call
  end
end

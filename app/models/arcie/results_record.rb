module Arcie
  # Base class for what an import writes while it runs: row results and progress.
  #
  # It has its own connection pool, so these writes are committed while the
  # import's transaction is still open, are visible to the page showing the
  # progress, and are kept when a test import rolls its transaction back.
  #
  # Not on SQLite: it has one writer at a time, so a connection of its own would wait for the
  # import's transaction to end. There the results share the import's connection, and are
  # written once its transaction is over, see {RowResult::Writer}.
  class ResultsRecord < ActiveRecord::Base
    self.abstract_class = true

    # @return [Boolean] whether the results have a connection of their own, as on every
    #   database but SQLite
    def self.own_connection?
      ApplicationRecord.connection_db_config.adapter != "sqlite3"
    end

    establish_connection ApplicationRecord.connection_db_config.configuration_hash if own_connection?
  end
end

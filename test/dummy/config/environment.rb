require_relative "application"

Dummy::Application.initialize!

# The dummy app has no migrations of its own: create the database, load the
# schema, and run the arcie and mensa engine migrations
begin
  ActiveRecord::Base.connection.verify!
rescue ActiveRecord::NoDatabaseError
  ActiveRecord::Tasks::DatabaseTasks.create_current
end

ActiveRecord::Schema.verbose = false
ActiveRecord::Migration.verbose = false
fresh = !ActiveRecord::Base.connection.table_exists?(:users)
load File.expand_path("../db/schema.rb", __dir__) if fresh

migration_paths = [ActiveStorage::Engine, Arcie::Rails::Engine, Mensa::Engine].map { |engine| engine.root.join("db/migrate").to_s }
ActiveRecord::MigrationContext.new(migration_paths).migrate

load File.expand_path("../db/seeds.rb", __dir__) if fresh && Rails.env.development?

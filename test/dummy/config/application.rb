require "rails"
require "active_record/railtie"
require "active_job/railtie"
require "action_controller/railtie"
require "action_view/railtie"
require "action_cable/engine"
require "active_storage/engine"
require "propshaft"
require "mensa"
require "arcie-rails"

module Dummy
  class Application < Rails::Application
    config.load_defaults Rails::VERSION::STRING.to_f
    config.root = File.expand_path("..", __dir__)
    config.eager_load = false
    config.enable_reloading = Rails.env.development?
    config.secret_key_base = "dummy-secret-key-base"
    config.hosts.clear
    config.active_record.maintain_test_schema = false
    config.action_controller.allow_forgery_protection = !Rails.env.test?
    config.active_storage.service = Rails.env.test? ? :test : :local
    # Imports run in the background, in the server process for the demo
    config.active_job.queue_adapter = Rails.env.test? ? :test : :async
    # Active Storage's migration uses this for record_id, mensa's exports have uuid ids. Only on
    # PostgreSQL (the default, see config/database.yml), the others have no uuid type: their
    # tables get bigint ids, mensa's its text ids
    postgresql = ENV["DATABASE_URL"].blank? || ENV["DATABASE_URL"].start_with?("postgres")
    config.generators { |g| g.orm :active_record, primary_key_type: :uuid } if postgresql
    config.logger = ENV["LOG"] ? Logger.new($stdout) : Logger.new(nil)
  end
end

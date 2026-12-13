require_relative "lib/arcie/rails/version"

Gem::Specification.new do |spec|
  spec.name = "arcie-rails"
  spec.version = Arcie::Rails::VERSION
  spec.authors = ["Tom de Grunt"]
  spec.email = ["tom@degrunt.nl"]

  spec.summary = "Rails UI for Arcie CSV imports and exports"
  spec.description = "A mountable Rails engine to upload, edit, test-import, import and export CSV files with Arcie."
  spec.homepage = "https://github.com/tdegrunt/arcie-rails"
  spec.license = "MIT"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = spec.homepage

  spec.files = Dir["{app,config,db,lib,vendor}/**/*", "README.md"]
  spec.require_paths = ["lib"]

  spec.add_dependency "arcie", ">= 0.1"
  spec.add_dependency "railties", ">= 7.1"
  spec.add_dependency "activerecord", ">= 7.1"
  spec.add_dependency "actionpack", ">= 7.1"
  spec.add_dependency "actionview", ">= 7.1"
  spec.add_dependency "activejob", ">= 7.1"
  spec.add_dependency "activestorage", ">= 7.1"
  # The editor's script and stylesheet are in app/javascript and app/assets, served by Propshaft
  spec.add_dependency "propshaft"
  spec.add_dependency "mensa", ">= 0.14.1"
end

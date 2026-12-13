ENV["RAILS_ENV"] = "test"

require_relative "dummy/config/environment"
require "rails/test_help"

# Calls a test's hook at points of an import's work, to change things meanwhile: :before_lock as a save
# locks the import, :before_sheet_json as the sheet's rows are written, :before_sheet_slice before each line of rows
# after the first (with the import and the line's number). None by default.
module ImportHooks
  mattr_accessor :hooks, default: {}

  def with_lock(...)
    ImportHooks.hooks[:before_lock]&.call(self)
    super
  end

  def write_sheet_lines(out, **)
    ImportHooks.hooks[:before_sheet_json]&.call(self)
    lines = 0
    self_import = self
    hooked = Object.new
    hooked.define_singleton_method(:<<) do |line|
      # The total is the first line, the first rows the second
      lines += 1
      ImportHooks.hooks[:before_sheet_slice]&.call(self_import, lines - 1) if lines > 2
      out << line
    end
    super(hooked, **)
  end
end
Arcie::Import.prepend(ImportHooks)

class ActiveSupport::TestCase
  # Calls hook at the point of an import's work named (see ImportHooks) during the block
  def with_import_hook(name, hook)
    ImportHooks.hooks[name] = hook
    yield
  ensure
    ImportHooks.hooks.delete(name)
  end

  def csv_file(content, filename = "products.csv")
    Rack::Test::UploadedFile.new(StringIO.new(content), "text/csv", original_filename: filename)
  end

  # Imports products with these importer options (and after_import) for the block
  def with_product_options(after_import: nil, **options)
    saved = Product.arcie_definitions
    definition = Product.arcie_importable_definition
    Product.arcie_definitions = saved.merge(nil => definition.with(options: definition.options.merge(options), after_import: after_import))
    yield
  ensure
    Product.arcie_definitions = saved
  end
end

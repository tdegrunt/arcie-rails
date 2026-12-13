# Opens 400,000 bin locations (test/fixtures/files/bin_locations_400k.csv.gz) in the editor and
# saves a few changes, as the browser does, with each request's time and memory: the sheet's
# rows as JSON lines, with the time to the first line of rows and to the last, untested and with every row's result, and a changes document (5 rows edited, 1 removed, 1 added). Run with `bundle exec rake bench:editor`.
require "zlib"

ActiveRecord::Base.logger = nil
Arcie::Rails.editable_rows = 1_000_000

def rss_mb
  File.read("/proc/self/status")[/VmRSS:\s+(\d+)/, 1].to_i / 1024.0
rescue Errno::ENOENT
  `ps -o rss= -p #{Process.pid}`.to_i / 1024.0
end

def measure(label)
  GC.start
  peak = before = rss_mb
  sampler = Thread.new do
    loop do
      peak = [peak, rss_mb].max
      sleep 0.05
    end
  end
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  result = yield
  seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  sampler.kill
  puts format("%-30s %5.1fs, rss %4.0f -> peak %4.0f MB (+%.0f) %s", label, seconds, before, peak, peak - before, result)
end

csv = Tempfile.new(["bin_locations_400k", ".csv"])
Zlib::GzipReader.open(File.expand_path("../fixtures/files/bin_locations_400k.csv.gz", __dir__)) { |gz| IO.copy_stream(gz, csv) }
csv.rewind
csv.gets
location_id = csv.gets.split(",")[1]
csv.rewind
upload = Rack::Test::UploadedFile.new(csv.path, "text/csv", original_filename: "bin_locations_400k.csv")
session = ActionDispatch::Integration::Session.new(Rails.application)
json = {"Accept" => "application/json"}

begin
  Location.create!(id: location_id, account: Account.create!(name: "Benchmark"), name: "Benchmark warehouse")
  import = Arcie::Import.create!(resource: "bin_location", upload: upload)
  path = "/arcie/imports/#{import.id}"

  sheet = -> { session.get(path, headers: json) && "#{(session.response.body.bytesize / 1_000_000.0).round(1)} MB" }
  # The lines as they're written: when the first line of rows is, and how many there are
  lines = lambda do |with_result|
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    first = count = bytes = 0
    out = Object.new
    out.define_singleton_method(:<<) do |line|
      count += 1
      bytes += line.bytesize
      first = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started if count == 2
    end
    import.write_sheet_lines(out, with_result: with_result)
    "first rows after #{first.round(3)}s, #{count} lines, #{(bytes / 1_000_000.0).round(1)} MB"
  end
  measure("GET sheet") { sheet.call }
  measure("sheet lines") { lines.call(false) }
  import.test!
  measure("GET sheet with results") { sheet.call }
  measure("sheet lines with results") { lines.call(true) }
  session.reset!

  # What the sheet submits: 5 rows edited, 1 removed, 1 added after the second
  columns = import.sheet_columns.reject { |column| column[:key] == "result" }
  blank = ->(id, name) { {"id" => id}.merge(columns.to_h { |column| [column[:key], (column[:label] == "name") ? name : nil] }) }
  changes = {
    columns: columns,
    changed: (1..5).to_h { |id| [id.to_s, blank.call(id.to_s, "renamed-#{id}")] },
    removed: ["7"],
    added: [blank.call("new-1", "new-1").merge("after" => "2")]
  }
  measure("PATCH changes") do
    session.patch(path, params: {import: {sheet: changes.to_json}, checksum: import.file.blob.checksum}, headers: json)
    "#{session.response.status}, #{import.reload.rows_count} rows"
  end
ensure
  # Outside the tests' transactions: leave the test database as it was
  Arcie::Import.find_each(&:destroy)
  BinLocation.delete_all
  Location.where(id: location_id).delete_all
  Account.where(name: "Benchmark").delete_all
end

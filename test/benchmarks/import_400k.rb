# Imports 400,000 bin locations (test/fixtures/files/bin_locations_400k.csv.gz, 27.6 MB
# unzipped) through Arcie::Import, tested and imported, as new records and then again as
# updates, with each run's time and memory. Run with `bundle exec rake bench`.
require "zlib"

ActiveRecord::Base.logger = nil

def rss_mb
  File.read("/proc/self/status")[/VmRSS:\s+(\d+)/, 1].to_i / 1024.0
rescue Errno::ENOENT
  `ps -o rss= -p #{Process.pid}`.to_i / 1024.0
end

# Unzipped to a temp file, which is uploaded as a user's file would be
csv = Tempfile.new(["bin_locations_400k", ".csv"])
Zlib::GzipReader.open(File.expand_path("../fixtures/files/bin_locations_400k.csv.gz", __dir__)) { |gz| IO.copy_stream(gz, csv) }
csv.rewind
csv.gets
location_id = csv.gets.split(",")[1]
upload = Rack::Test::UploadedFile.new(csv.path, "text/csv", original_filename: "bin_locations_400k.csv")

begin
  Location.create!(id: location_id, account: Account.create!(name: "Benchmark"), name: "Benchmark warehouse")
  [["test", :test!], ["import", :import!], ["test (updates)", :test!], ["import (updates)", :import!]].each do |label, run|
    GC.start
    peak = before = rss_mb
    sampler = Thread.new do
      loop do
        peak = [peak, rss_mb].max
        sleep 0.25
      end
    end
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    import = Arcie::Import.create!(resource: "bin_location", upload: upload)
    uploaded = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    import.public_send(run)
    seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - uploaded
    sampler.kill
    puts format("%-18s %-12s %d/%d rows, upload %.1fs, run %.1fs (%d rows/s), rss %.0f -> peak %.0f MB",
      label, import.status, import.imported_count, import.rows_count, uploaded - started, seconds, import.rows_count / seconds, before, peak)
  end
ensure
  # Outside the tests' transactions: leave the test database as it was
  Arcie::Import.find_each(&:destroy)
  BinLocation.delete_all
  Location.where(id: location_id).delete_all
  Account.where(name: "Benchmark").delete_all
end

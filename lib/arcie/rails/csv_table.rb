require "csv"
require "tempfile"

module Arcie
  module Rails
    # Converts between CSV text and the headers and rows edited in the UI.
    #
    # Parsing follows {Arcie::Importer#import}: comment lines are skipped and the
    # separator is detected the same way, so row numbers match the importer's
    # {Arcie::Importer#result} keys.
    class CsvTable
      COMMENT_LINE = /^#/
      BOM = "\xEF\xBB\xBF".b

      attr_reader :headers, :rows

      # @param headers [Array<String>] Column names
      # @param rows [Array<Array<String, nil>>] Row values, in header order
      def initialize(headers, rows)
        @headers = headers.map(&:to_s)
        @rows = rows.map { |row| Array.new(@headers.size) { |index| presence(row[index]) } }
      end

      # Parses CSV text.
      #
      # @param data [String] CSV text
      # @return [CsvTable]
      def self.parse(data)
        data = normalize(data)
        return new([], []) if data.strip.empty?

        table = CSV.parse(data, headers: true, skip_lines: COMMENT_LINE, col_sep: col_sep(data))
        headers = table.headers.map { |header| header.to_s.strip }
        new(headers, table.map(&:fields))
      end

      # Counts the data rows of CSV text or a CSV file, reading one row at a time.
      #
      # @param data [String, IO] UTF-8 CSV text, or an IO of it, which is rewound afterwards
      # @return [Integer] Number of rows, excluding the header and comment lines
      def self.count_rows(data)
        _headers, rows = read(data)
        rows.count
      ensure
        data.rewind if data.respond_to?(:rewind)
      end

      # Reads CSV text or a CSV file one row at a time.
      #
      # @param data [String, IO] UTF-8 CSV text, or an IO of it
      # @return [Array(Array<String>, Enumerator)] The headers, and an enumerator of each row's
      #   fields with its 1-based row number, which reads the rows as it goes
      def self.read(data)
        csv = CSV.new(data, skip_lines: COMMENT_LINE, col_sep: col_sep(data))
        headers = (csv.shift || []).map { |header| header.to_s.strip }
        [headers, csv.each.with_index(1)]
      end

      # Detects the separator like {Arcie::Importer} does
      def self.col_sep(data)
        start = data.is_a?(String) ? data[0, 128] : data.read(128).tap { data.rewind }
        start.to_s.include?(";") ? ";" : ","
      end
      private_class_method :col_sep

      # Converts uploaded bytes to UTF-8 without a byte order mark.
      #
      # Files that are not valid UTF-8 are assumed to be Windows-1252, which is
      # what most spreadsheet apps write when they do not write UTF-8.
      #
      # @param data [String] Raw CSV bytes
      # @return [String] UTF-8 CSV text
      def self.normalize(data)
        data = data.b.delete_prefix(BOM).force_encoding(Encoding::UTF_8)
        data = data.force_encoding(Encoding::Windows_1252).encode(Encoding::UTF_8) unless data.valid_encoding?
        data
      end

      # Converts an uploaded file to UTF-8 without a byte order mark, as {.normalize}, a line
      # at a time: a file that already is comes back as it is, another as a new temp file.
      #
      # @param io [IO] The uploaded file
      # @return [IO] UTF-8 CSV, rewound
      def self.normalize_file(io)
        io.binmode
        io.rewind
        bom = io.read(BOM.bytesize) == BOM
        io.rewind unless bom
        utf8 = io.each_line.all? { |line| line.force_encoding(Encoding::UTF_8).valid_encoding? }
        io.rewind
        return io.tap { |file| file.set_encoding(Encoding::UTF_8) } if utf8 && !bom

        Tempfile.new(["arcie", ".csv"], encoding: Encoding::UTF_8).tap do |file|
          io.read(BOM.bytesize) if bom
          io.each_line do |line|
            line.force_encoding(Encoding::UTF_8)
            line = line.force_encoding(Encoding::Windows_1252).encode(Encoding::UTF_8) unless utf8
            file.write(line)
          end
          file.rewind
        end
      end

      # Returns the symbol the importer derives from a CSV header.
      #
      # @param header [String] CSV header
      # @return [Symbol]
      def self.column_name(header)
        CSV::HeaderConverters[:symbol].call(header.to_s)
      end

      # @return [String] Comma separated CSV text
      def to_csv
        CSV.generate do |csv|
          csv << headers
          rows.each { |row| csv << row }
        end
      end

      # Returns a table with only the given rows.
      #
      # @param row_numbers [Array<Integer>] 1-based row numbers
      # @return [CsvTable]
      def slice(row_numbers)
        self.class.new(headers, row_numbers.filter_map { |number| rows[number - 1] })
      end

      private

      def presence(value)
        value = value.to_s
        value.empty? ? nil : value
      end
    end
  end
end

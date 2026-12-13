require "test_helper"

class CsvTableTest < ActiveSupport::TestCase
  test "parses headers and rows, skipping comments like the importer" do
    table = Arcie::Rails::CsvTable.parse("# products\nname , number\nPhone,P1\n# skipped\n,P2\n")

    assert_equal ["name", "number"], table.headers
    assert_equal [["Phone", "P1"], [nil, "P2"]], table.rows
  end

  test "parses semicolon separated files" do
    table = Arcie::Rails::CsvTable.parse("name;number\n\"A; B\";P1\n")

    assert_equal [["A; B", "P1"]], table.rows
  end

  test "normalizes a byte order mark and Windows-1252 bytes" do
    data = "\xEF\xBB\xBFname\nCaf\xE9\n".b

    assert_equal "name\nCafé\n", Arcie::Rails::CsvTable.normalize(data)
  end

  test "pads short rows and writes comma separated CSV" do
    table = Arcie::Rails::CsvTable.new(["name", "number"], [["Phone"], ["", "P2"]])

    assert_equal "name,number\nPhone,\n,P2\n", table.to_csv
  end

  test "slices rows by 1-based row number" do
    table = Arcie::Rails::CsvTable.new(["name"], [["A"], ["B"], ["C"]])

    assert_equal [["A"], ["C"]], table.slice([1, 3]).rows
  end

  test "derives the importer column name from a header" do
    assert_equal :customer_reference_number, Arcie::Rails::CsvTable.column_name(" Customer Reference Number ")
  end
end

require "test_helper"

class ControllersTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include Arcie::Rails::Engine.routes.url_helpers

  setup do
    @account = Account.create!(name: "Acme")
    Product.create!(name: "Phone", number: "P1")
  end

  def default_url_options
    {script_name: "/arcie"}
  end

  test "lists recent imports in a mensa table" do
    get imports_path

    assert_response :success
    assert_includes response.body, "arcie_imports"
    assert_match(/<script type="importmap"/, response.body)
  end

  test "the imports table answers readable? from tables_readable" do
    assert Arcie::ImportsTable.new.readable?

    Arcie::Rails.tables_readable = -> { false }
    refute Arcie::ImportsTable.new.readable?
  ensure
    Arcie::Rails.tables_readable = -> { true }
  end

  test "the imports table's user column selects the user's name, and is left out when users aren't tracked" do
    user = User.create!(first_name: "Ada", last_name: "Lovelace")
    Arcie::Import.create!(resource: "product", filename: "recent.csv", data: "number\n", user: user)
    assert_nil Arcie::ImportsTable.definition.dig(:columns, :user, :attribute)

    assert_equal "Ada Lovelace", Arcie::ImportsTable.new.selected_scope.first[:user]

    Arcie::Rails.user_class = nil
    refute Arcie::ImportsTable.new.column(:user)
  ensure
    Arcie::Rails.user_class = "User"
  end

  test "attributes imports to the current user" do
    user = User.create!(first_name: "Ada", last_name: "Lovelace")

    post imports_path, params: {import: {resource: "product"}, template: 1}

    assert_equal user, Arcie::Import.recent.first.user
    follow_redirect!
    assert_includes response.body, "by Ada Lovelace"
  end

  test "creates, lists and finds only the current owner's imports" do
    other = Arcie::Import.create!(resource: "product", filename: "other.csv", data: "number\n", owner: Account.create!(name: "Other"))
    owner = @account
    Arcie::Rails.current_owner = -> { owner }

    post imports_path, params: {import: {resource: "product"}, template: 1}
    import = Arcie::Import.recent.first
    assert_equal @account, import.owner

    get import_path(other)
    assert_response :not_found
    assert_equal [import], Arcie::Rails.imports.to_a

    import.update!(status: "test_failed")
    import.row_results.create!(row_number: 1, messages: {"name" => ["can't be blank"]})
    post retry_failed_import_path(import)
    assert_equal @account, Arcie::Import.recent.first.owner
  ensure
    Arcie::Rails.current_owner = nil
  end

  test "shows the upload form with importable columns" do
    get new_import_path

    assert_response :success
    assert_includes response.body, "Sales orders"
    assert_includes response.body, "<code>contact_city</code>"
  end

  test "the upload and export pages leave out importers with a target" do
    get new_import_path
    assert_response :success
    assert_not_includes response.body, "location-account"

    get new_export_path
    assert_response :success
    assert_not_includes response.body, "location-account"

    assert_no_difference -> { Arcie::Export.count } do
      post exports_path, params: {export: {resource: "location-account"}}
    end
    assert_redirected_to new_export_path
  end

  test "new for a target shows that importer only, with the target in the form" do
    get new_import_path(resource: "location-account", target: sgid)

    assert_response :success
    assert_select "input[type=hidden][name='import[target]'][value=?]", sgid
    assert_select "input[type=hidden][name='import[resource]'][value=?]", "location-account"
    assert_select "select#arcie-resource", 0
    assert_select ".arcie-columns-for", 1
    assert_includes response.body, "<code>name</code>"
  end

  test "the sample of a target importer" do
    get new_import_path(resource: "location-account", target: sgid, format: :csv)

    assert_response :success
    assert_includes response.body.lines.first, "name"
  end

  test "create imports into the target" do
    post imports_path, params: {import: {resource: "location-account", target: sgid, file: csv_file("name\nDock\n", "locations.csv")}}

    import = Arcie::Import.recent.first
    assert_redirected_to import_path(import)
    assert_equal @account, import.target
    assert_equal "location-account", import.resource
  end

  test "a template of a target importer is made in the target's scope" do
    post imports_path, params: {import: {resource: "location-account", target: sgid}, template: 1}

    import = Arcie::Import.recent.first
    assert_equal @account, import.target
    assert_includes import.data.lines.first, "name"
  end

  test "an import of current data goes into the target" do
    post imports_path, params: {import: {resource: "location-account", target: sgid}, export: 1}

    assert_equal @account, Arcie::Import.recent.first.target
  end

  test "a target that isn't signed, is tampered, of another class or not in the target scope is not found" do
    tampered = sgid.dup
    tampered[-3] = (tampered[-3] == "a") ? "b" : "a"
    foreign = Product.first.to_sgid(for: "arcie").to_s
    other_purpose = @account.to_sgid(for: "other").to_s
    bad = [nil, "", "nonsense", @account.to_gid.to_s, tampered, foreign, other_purpose]

    bad.each do |target|
      get new_import_path(resource: "location-account", target: target)
      assert_response :not_found, "new with #{target.inspect}"
      get new_import_path(resource: "location-account", target: target, format: :csv)
      assert_response :not_found, "sample with #{target.inspect}"
      assert_no_difference -> { Arcie::Import.count } do
        post imports_path, params: {import: {resource: "location-account", target: target, file: csv_file("name\nDock\n")}}
        assert_response :not_found, "create with #{target.inspect}"
        post imports_path, params: {import: {resource: "location-account", target: target}, template: 1}
        assert_response :not_found
        post imports_path, params: {import: {resource: "location-account", target: target}, export: 1}
        assert_response :not_found
      end
    end

    # The target as the form sends it, or as a parameter of the page
    get new_import_path(resource: "location-account")
    assert_response :not_found

    Location.arcie_importable :account, target_scope: -> { Account.where.not(id: @account.id) }, scope: ->(account) { account.locations },
      deny: ["account_*", "bin_location_*"]
    get new_import_path(resource: "location-account", target: sgid)
    assert_response :not_found
    post imports_path, params: {import: {resource: "location-account", target: sgid, file: csv_file("name\nDock\n")}}
    assert_response :not_found
  ensure
    Location.arcie_importable :account, target_scope: -> { Account.all }, scope: ->(account) { account.locations },
      deny: ["account_*", "bin_location_*"]
  end

  test "a target given for an importer without one is ignored" do
    post imports_path, params: {import: {resource: "product", target: sgid, file: csv_file("number,name\nP2,Tablet\n")}}

    assert_nil Arcie::Import.recent.first.target
  end

  test "earlier imports of a target are its own" do
    other = Account.create!(name: "Other")
    mine = Arcie::Import.create!(resource: "location-account", target: @account, filename: "mine.csv", data: "name\n")
    theirs = Arcie::Import.create!(resource: "location-account", target: other, filename: "theirs.csv", data: "name\n")

    get new_import_path(resource: "location-account", target: sgid)

    assert_select "a[href=?]", import_path(mine)
    assert_select "a[href=?]", import_path(theirs), 0
  end

  test "an import whose target is outside the target scope is not found, to show or to change" do
    import = Arcie::Import.create!(resource: "location-account", target: @account, filename: "mine.csv", data: "name\nDock\n")
    get import_path(import)
    assert_response :success

    Location.arcie_importable :account, target_scope: -> { Account.where.not(id: @account.id) }, scope: ->(account) { account.locations },
      deny: ["account_*", "bin_location_*"]
    get import_path(import)
    assert_response :not_found
    post perform_import_path(import)
    assert_response :not_found
    post dry_run_import_path(import)
    assert_response :not_found
    delete import_path(import)
    assert_response :not_found
    assert Arcie::Import.exists?(import.id)
  ensure
    Location.arcie_importable :account, target_scope: -> { Account.all }, scope: ->(account) { account.locations },
      deny: ["account_*", "bin_location_*"]
  end

  test "an import whose target was deleted is not found" do
    import = Arcie::Import.create!(resource: "location-account", target: @account, filename: "mine.csv", data: "name\nDock\n")
    @account.destroy

    get import_path(import)

    assert_response :not_found
  end

  test "the job fails an import whose target was deleted, rather than raising" do
    import = Arcie::Import.create!(resource: "location-account", target: @account, filename: "mine.csv", data: "name\nDock\n")
    import.start!(test: false)
    @account.destroy

    assert_nothing_raised { perform_enqueued_jobs }

    import.reload
    assert_equal "import_failed", import.status
    assert_match(/no longer exists/, import.error_message)
  end

  test "a NoMethodError from the target scope isn't taken for a missing target" do
    Location.arcie_importable :account, target_scope: -> { Account.nonexistent_scope }, scope: ->(account) { account.locations },
      deny: ["account_*", "bin_location_*"]
    get new_import_path(resource: "location-account", target: sgid)
    # An error in the host's scope is a server error, not a missing target
    assert_response :internal_server_error
  ensure
    Location.arcie_importable :account, target_scope: -> { Account.all }, scope: ->(account) { account.locations },
      deny: ["account_*", "bin_location_*"]
  end

  test "a target whose signature expired is not found" do
    link = sgid
    travel 2.months do
      get new_import_path(resource: "location-account", target: link)
      assert_response :not_found
    end
    get new_import_path(resource: "location-account", target: link)
    assert_response :success
  end

  test "an import of a target shows its editor with the target's importer" do
    import = Arcie::Import.create!(resource: "location-account", target: @account, filename: "mine.csv", data: "name\nDock\n")

    get import_path(import)

    assert_response :success
  end

  test "uploads a CSV file" do
    post imports_path, params: {import: {resource: "product", file: csv_file("number,name\nP2,Tablet\n")}}

    import = Arcie::Import.recent.first
    assert_redirected_to import_path(import)
    assert_equal "products.csv", import.filename
    assert_equal "number,name\nP2,Tablet\n", import.data
  end

  test "stores an upload as UTF-8 without a byte order mark, from Windows-1252 too" do
    post imports_path, params: {import: {resource: "product", file: csv_file("\xEF\xBB\xBFnumber,name\nP2,Caf\xC3\xA9\n".b)}}
    assert_equal "number,name\nP2,Café\n", Arcie::Import.recent.first.data

    post imports_path, params: {import: {resource: "product", file: csv_file("number,name\nP2,Caf\xE9\n".b)}}
    import = Arcie::Import.recent.first
    assert_equal "number,name\nP2,Café\n", import.data
    assert_equal 1, import.rows_count
  end

  test "an import too large to edit shows no table, and saves none" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,Phone\nP2,Tablet\n")
    editable_rows, Arcie::Rails.editable_rows = Arcie::Rails.editable_rows, 1
    begin
      get import_path(import)
      assert_includes response.body, "too many to edit here"
      assert_select "mensa-sheet", 0

      get import_path(import, format: :json)
      assert_response :unprocessable_content

      patch import_path(import), params: {import: {sheet: sheet_changes(import).to_json}, checksum: import.file.blob.checksum}
      assert_response :unprocessable_content
    ensure
      Arcie::Rails.editable_rows = editable_rows
    end
    assert_equal 2, import.reload.rows_count
  end

  test "creates an import from the template or the current data" do
    post imports_path, params: {import: {resource: "product"}, template: 1}
    assert_equal "name,number,price_cents\n", Arcie::Import.recent.first.data

    post imports_path, params: {import: {resource: "product"}, export: 1}
    import = Arcie::Import.recent.first
    assert_redirected_to import_path(import)
    assert_equal "exporting", import.status
    perform_enqueued_jobs
    assert_equal "name,number,price_cents\nPhone,P1,\n", import.reload.data
  end

  test "an import being exported" do
    import = Arcie::Rails.imports.new(resource: "product")
    import.start_export!

    get import_path(import)
    assert_response :success
    assert_includes response.body, "Exporting"
    assert_includes response.body, "0 of 1 records"
    assert_includes response.body, "Delete"
    refute_includes response.body, "Test import"
    refute_includes response.body, "Download CSV"
    refute_includes response.body, "mensa-sheet"

    get import_path(import, format: :json)
    assert_response :unprocessable_content
    get import_path(import, format: :csv)
    assert_response :not_found

    post dry_run_import_path(import)
    assert_equal "This import is still running", flash[:alert]
    post perform_import_path(import)
    assert_equal "This import is still running", flash[:alert]
    post retry_failed_import_path(import)
    assert_equal "This import is still running", flash[:alert]
    patch import_path(import), params: {import: {sheet: "{}"}, checksum: "x"}
    assert_response :conflict
    assert_equal ["This import is still running"], response.parsed_body["errors"]

    post stop_import_path(import)
    assert_equal "exporting", import.reload.status

    assert_difference -> { Arcie::Import.count }, -1 do
      delete import_path(import)
    end
  end

  test "a failed export shows its error and Delete" do
    import = Arcie::Rails.imports.new(resource: "product")
    import.start_export!
    import.update_columns(status: "export_failed", error_message: "RuntimeError: boom")

    get import_path(import)

    assert_response :success
    assert_includes response.body, "The export of the current data failed."
    assert_includes response.body, "RuntimeError: boom"
    assert_includes response.body, "Delete"
    refute_includes response.body, "Test import"
    refute_includes response.body, "mensa-sheet"
  end

  test "an import whose export failed refuses runs and saves" do
    import = Arcie::Rails.imports.new(resource: "product")
    import.start_export!
    import.update_columns(status: "export_failed", error_message: "RuntimeError: boom")

    assert_no_enqueued_jobs do
      post dry_run_import_path(import)
      assert_equal "This import has no file: its export failed", flash[:alert]
      post perform_import_path(import)
      assert_equal "This import has no file: its export failed", flash[:alert]
      post retry_failed_import_path(import)
      assert_equal "This import has no file: its export failed", flash[:alert]
      patch import_path(import), params: {import: {sheet: "{}"}, checksum: "x"}
      assert_response :conflict
      assert_equal ["This import has no file: its export failed"], response.parsed_body["errors"]
    end
    assert_equal "export_failed", import.reload.status
  end

  test "earlier imports without a file have no File or Results links, and a failed export shows no stats" do
    exporting = Arcie::Rails.imports.new(resource: "product")
    exporting.start_export!
    failed = Arcie::Rails.imports.new(resource: "product")
    failed.start_export!
    failed.update_columns(status: "export_failed", error_message: "RuntimeError: boom")

    get new_import_path(resource: "product")

    assert_response :success
    assert_select "a[href=?]", import_path(exporting)
    assert_select "a[href=?]", import_path(failed)
    assert_select "a[href=?]", import_path(exporting, format: :csv), 0
    assert_select "a[href=?]", import_path(failed, format: :csv), 0
    assert_select "a", text: "Results", count: 0

    get import_path(failed)
    assert_response :success
    assert_select ".arcie-stats", 0
  end

  test "an export_failed import has not run" do
    import = Arcie::Import.new(resource: "product", status: "export_failed", error_message: "boom")

    assert_not import.ran?
  end

  test "a conflict for an import without a file is answered as JSON for a JSON request" do
    import = Arcie::Rails.imports.new(resource: "product")
    import.start_export!
    import.update_columns(status: "export_failed", error_message: "RuntimeError: boom")

    post perform_import_path(import, format: :json)

    assert_response :conflict
    assert_equal ["This import has no file: its export failed"], response.parsed_body["errors"]
  end

  test "the editor partial shows the progress of an import being exported" do
    import = Arcie::Rails.imports.new(resource: "product")
    import.start_export!

    html = Arcie::ApplicationController.render(partial: "arcie/imports/editor", locals: {import: import})

    assert_includes html, "Exporting"
    refute_includes html, "mensa-sheet"
  end

  test "rejects an upload without a file" do
    post imports_path, params: {import: {resource: "product"}}

    assert_response :unprocessable_entity
  end

  test "returns 404 for unknown resources" do
    post imports_path, params: {import: {resource: "contact"}, template: 1}

    assert_response :not_found
  end

  test "serves the sheet's rows with each row's result" do
    import = Arcie::Import.create!(resource: "product", data: "Number,name,colour\nP1,Phone,red\nP2,\n")
    import.test!

    get import_path(import, format: :json)

    assert_equal [["1", "Updated", "P1", "Phone", "red"], ["2", "Name can't be blank", "P2", nil, nil]], sheet_rows
    assert_equal({"2" => {"f__1" => "can't be blank"}}, sheet_errors)
  end

  test "the rows are JSON lines, the total first" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,Phone\nP2,Tablet\nP3,Ring\n")

    get import_path(import, format: :json)

    assert_response :success
    assert_equal "application/x-ndjson; charset=utf-8", response.headers["Content-Type"]
    # A proxy such as nginx would otherwise buffer the lines, and the sheet see them only at the end
    assert_equal "no", response.headers["X-Accel-Buffering"]
    assert response.body.end_with?("\n")
    assert_equal({"total" => 3}, sheet_lines.first)
    assert_equal [["1", "P1", "Phone"], ["2", "P2", "Tablet"], ["3", "P3", "Ring"]], sheet_rows
  end

  test "the first 100 rows are a line of their own, then lines of 1,000" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\n" + (1..1250).map { |n| "P#{n},Name #{n}\n" }.join)

    get import_path(import, format: :json)

    lines = sheet_lines
    assert_equal({"total" => 1250}, lines.first)
    assert_equal [100, 1000, 150], lines.drop(1).map { |line| line["rows"].size }
    assert_equal ("1".."1250").to_a, lines.drop(1).flat_map { |line| line["rows"].map(&:first) }
  end

  test "a failed row's errors are on the line with its row, and lines without any leave errors out" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\n" + (1..150).map { |n| "P#{n},#{"Name" unless n == 120}\n" }.join)
    import.test!

    get import_path(import, format: :json)

    lines = sheet_lines.drop(1)
    assert_equal [100, 50], lines.map { |line| line["rows"].size }
    assert_not lines.first.key?("errors")
    assert_equal({"120" => {"f__1" => "can't be blank"}}, lines.last["errors"])
    assert_includes lines.last["rows"].map(&:first), "120"
  end

  test "an import without rows is only its total" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\n")

    get import_path(import, format: :json)

    assert_equal [{"total" => 0}], sheet_lines
  end

  test "an import whose rows weren't counted has a total of 0, not null" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\n")
    import.update_column(:rows_count, nil)

    get import_path(import, format: :json)

    assert_equal [{"total" => 0}], sheet_lines
  end

  test "a stopped run's partial results are valid lines" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,Phone\nP2,\nP3,Ring\n")
    import.test!
    import.row_results.where(row_number: 3).delete_all
    import.update!(status: "test_failed", error_message: "Stopped")

    get import_path(import, format: :json)

    assert_equal [["1", "Updated", "P1", "Phone"], ["2", "Name can't be blank", "P2", nil], ["3", nil, "P3", "Ring"]], sheet_rows
    assert_equal({"2" => {"f__1" => "can't be blank"}}, sheet_errors)
  end

  test "an error is on the column its header maps to" do
    import = Arcie::Import.create!(resource: "product", data: "Artikelnummer,Naam\nP2,\n")

    with_product_options(columns: {number: {header: "Artikelnummer"}, name: {header: "Naam"}}) do
      import.test!
      get import_path(import, format: :json)
    end

    assert_equal({"1" => {"f__1" => "can't be blank"}}, sheet_errors)
  end

  test "an error on an association marks its _id column, one on base or without a column the row" do
    import = Arcie::Import.create!(resource: "location", data: "id,account_id,name\nwh-1,0,Warehouse\nwh-2,#{@account.id},Two\n")
    import.test!
    import.row_results.find_by!(row_number: 2).update!(messages: {"base" => ["Broken"], "colour" => ["is odd"], "name" => ["is taken", "is short"]})

    get import_path(import, format: :json)

    errors = sheet_errors
    assert_equal({"f__1" => "must exist"}, errors["1"])
    assert_equal({"f__2" => "is taken, is short", "_row" => "Broken; Colour is odd"}, errors["2"])
  end

  test "an untested import has no result column" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,Phone\n")

    assert_equal "f__0", import.sheet_columns.first[:key]
    get import_path(import, format: :json)

    assert_equal [["1", "P1", "Phone"]], sheet_rows
    assert_equal({}, sheet_errors)
  end

  test "a row the run didn't reach has no result" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,Phone\nP2,Tablet\n")
    import.test!
    import.row_results.where(row_number: 2).delete_all

    get import_path(import, format: :json)

    assert_equal [["1", "Updated", "P1", "Phone"], ["2", nil, "P2", "Tablet"]], sheet_rows
    assert_equal({key: "result", label: "Result", type: :text, readonly: true, frozen: true}, import.sheet_columns.first)
  end

  test "the rows have a result when the page has the result column, whatever happened since it was shown" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,Phone\n")

    get import_path(import, format: :json, result: 1)
    assert_equal [["1", nil, "P1", "Phone"]], sheet_rows

    import.test!
    get import_path(import, format: :json, result: 0)
    assert_equal [["1", "P1", "Phone"]], sheet_rows

    # Without it, as the import is
    get import_path(import, format: :json)
    assert_equal [["1", "Updated", "P1", "Phone"]], sheet_rows
  end

  test "the editor's rows url says whether the page has the result column" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,Phone\n")

    get import_path(import)
    assert_equal "/arcie/imports/#{import.id}.json?result=0", sheet_config["rowsUrl"]
    assert_equal "f__0", sheet_config["columns"].first["key"]

    import.test!
    get import_path(import)
    assert_equal "/arcie/imports/#{import.id}.json?result=1", sheet_config["rowsUrl"]
    assert_equal "result", sheet_config["columns"].first["key"]
  end

  test "renders the editor" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,\n")
    import.import!

    get import_path(import)

    assert_response :success
    assert_includes response.body, "<mensa-sheet"
    assert_includes response.body, "/arcie/imports/#{import.id}.json"
    assert_select "form[data-arcie-editor][action='/arcie/imports/#{import.id}'] input[name='_method'][value='patch']"
    assert_select "form[data-arcie-editor] input[type=hidden][name='checksum'][value=?]", import.file.blob.checksum
    assert_select "form[data-arcie-editor] input[type=hidden][name='import[sheet]']"
    assert_select "form[data-arcie-editor] button[name='test'][value='1']", text: "Save & test"
    assert_select "form[data-arcie-editor] [data-arcie-dirty][hidden]", text: "Unsaved changes"
    refute_includes response.body, "<arcie-editor"
    # A module preloaded from the header would keep Firefox from using the import map Mensa's sheet loads with
    refute_includes response.headers["Link"].to_s, "modulepreload"
    assert_includes response.body, "Retry 1 failed rows"
  end

  test "the editor's columns say which are imported, and the form has the importer's columns to tell later" do
    import = Arcie::Import.create!(resource: "product", data: "Number,name,colour\nP2,Tablet,red\n")

    get import_path(import)

    columns = JSON.parse(css_select("mensa-sheet script[type='application/json']").first.text)["columns"]
    assert_equal [["Number", "number", nil], ["name", "name", nil], ["colour", "Not imported", "arcie-col-ignored"]],
      columns.map { |column| column.values_at("label", "hint", "className") }
    importer = JSON.parse(css_select("form[data-arcie-editor]").first["data-importer"])
    assert_includes importer["columns"], "price_cents"
    assert_equal "price_cents", importer["column_headers"]["price_cents"]
    assert_equal({}, importer["header_map"])
  end

  test "tests an uploaded file at once when asked to" do
    post imports_path, params: {import: {resource: "product", file: csv_file("number,name\nP2,Tablet\n")}, test: 1}

    import = Arcie::Import.recent.first
    assert_redirected_to import_path(import)
    assert_equal "test_passed", import.status
    assert_nil Product.find_by(number: "P2")
  end

  test "tests a larger file in the background" do
    Arcie::Rails.inline_test_rows = 0

    assert_enqueued_with(job: Arcie::ImportJob) do
      post imports_path, params: {import: {resource: "product", file: csv_file("number,name\nP2,Tablet\n")}, test: 1}
    end
    assert_equal "testing", Arcie::Import.recent.first.status
  ensure
    Arcie::Rails.inline_test_rows = 1000
  end

  test "renders a page for a Turbo frame, as a dialog, without the layout" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,\n")

    get import_path(import), headers: {"Turbo-Frame" => "dialog"}

    assert_response :success
    refute_includes response.body, "arcie-header"
    assert_includes response.body, "<mensa-sheet"
  end

  test "lists the earlier imports of the importer on its upload form" do
    import = Arcie::Import.create!(resource: "product", filename: "earlier.csv", data: "number,name\nP2,Tablet\n")
    Arcie::Import.create!(resource: "order", filename: "orders.csv", data: "customer_reference_number\n")
    import.import!

    get new_import_path(resource: "product")

    assert_includes response.body, "earlier.csv"
    assert_includes response.body, import_path(import, format: :csv, results: 1)
    refute_includes response.body, "orders.csv"
  end

  test "downloads an importer's sample" do
    get new_import_path(resource: "product-supplier", format: :csv)

    assert_equal "Omschrijving,Artikelnummer\n", response.body
  end

  test "downloads the results of the last run" do
    import = Arcie::Import.create!(resource: "product", filename: "p.csv", data: "number,name\nP1,Phone\nP2,\nP3,Tablet\n")
    import.import!

    get import_path(import, format: :csv, results: 1)
    follow_storage_redirects

    assert_equal "attachment", response.headers["Content-Disposition"].split(";").first
    assert_includes response.headers["Content-Disposition"], "p-results.csv"
    assert_equal "number,name,Result\nP1,Phone,Updated\nP2,,Name can't be blank\nP3,Tablet,Inserted\n", response.body
  end

  test "saves the sheet's changes: rows edited, removed and added in place, columns renamed, removed and added" do
    import = Arcie::Import.create!(resource: "product", data: "number,name,colour\nP1,Phone,red\nP2,Tablet,blue\nP3,Watch,green\n")

    patch import_path(import), params: {
      import: {sheet: sheet_changes(import,
        columns: [{key: "f__0", label: "Name", type: "text", extra: true}, {key: "f__1", label: "name", type: "text", extra: true}, {key: "price_cents", label: "price_cents", type: "text", extra: true}],
        changed: {"2" => {"id" => "2", "f__0" => "P2", "f__1" => "Big tablet", "price_cents" => "250"}},
        removed: ["3"],
        added: [{"id" => "r_ab12cd34", "after" => "1", "f__0" => "P4", "f__1" => "Ring"}]).to_json},
      checksum: import.file.blob.checksum
    }

    assert_response :success
    assert_equal import_path(import), response.parsed_body["location"]
    import.reload
    assert_equal "Name,name,price_cents\nP1,Phone,\nP4,Ring,\nP2,Big tablet,250\n", import.data
    assert_equal 3, import.rows_count
    assert_equal "draft", import.status
  end

  test "saves the sheet's changes, keeping empty cells in place, and tests them" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,\n")

    perform_enqueued_jobs do
      patch import_path(import), params: {
        import: {sheet: sheet_changes(import,
          columns: [{key: "f__0", label: "number", type: "text", extra: true}, {key: "f__1", label: "name", type: "text", extra: true}, {key: "price_cents", label: "price_cents", type: "text", extra: true}],
          changed: {"1" => {"id" => "1", "f__0" => nil, "f__1" => "Tablet", "price_cents" => "100"}}).to_json},
        checksum: import.file.blob.checksum,
        test: 1
      }
    end

    assert_response :success
    import.reload
    assert_equal "number,name,price_cents\n,Tablet,100\n", import.data
    assert_equal "test_failed", import.status
  end

  test "refuses a sheet for a file that changed since the page was opened" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,\n")

    patch import_path(import), params: {
      import: {sheet: sheet_changes(import, removed: ["1"]).to_json},
      checksum: "stale"
    }

    assert_response :conflict
    assert_equal ["This import changed since you opened it, reload it"], response.parsed_body["errors"]
    assert_equal "number,name\nP2,\n", import.reload.data
  end

  test "refuses a save whose file changed after it was checked, before it was applied" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,\nP3,\n")
    checksum = import.file.blob.checksum
    # Another save, applied while this one was parsed
    other_save = ->(_import) { Arcie::Import.find(import.id).update!(data: "number,name\nP9,Other\n") }

    with_import_hook(:before_lock, other_save) do
      patch import_path(import), params: {import: {sheet: sheet_changes(import, removed: ["1"]).to_json}, checksum: checksum}
    end

    assert_response :conflict
    assert_equal ["This import changed since you opened it, reload it"], response.parsed_body["errors"]
    assert_equal "number,name\nP9,Other\n", import.reload.data
  end

  test "refuses a save once a run started after it was checked" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,\n")
    started = ->(_import) { Arcie::Import.find(import.id).update!(status: "testing") }

    with_import_hook(:before_lock, started) do
      patch import_path(import), params: {import: {sheet: sheet_changes(import, removed: ["1"]).to_json}, checksum: import.file.blob.checksum}
    end

    assert_response :conflict
    assert_equal ["This import is still running"], response.parsed_body["errors"]
    assert_equal "number,name\nP2,\n", import.reload.data
  end

  test "refuses an invalid sheet" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,\n")
    columns = [{key: "result", label: "Result", type: "number"}] + import.sheet_columns

    patch import_path(import), params: {import: {sheet: sheet_changes(import, columns: columns, removed: ["1"]).to_json}, checksum: import.file.blob.checksum}

    assert_response :unprocessable_content
    assert response.parsed_body["errors"].first.present?
    assert_equal "number,name\nP2,\n", import.reload.data
  end

  test "refuses a sheet that isn't JSON" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,\n")

    patch import_path(import), params: {import: {sheet: "nope"}, checksum: import.file.blob.checksum}

    assert_response :unprocessable_content
  end

  test "refuses changed and removed rows that aren't row numbers" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,\n")

    patch import_path(import), params: {import: {sheet: sheet_changes(import, removed: ["r_1"]).to_json}, checksum: import.file.blob.checksum}
    assert_response :unprocessable_content

    patch import_path(import), params: {import: {sheet: sheet_changes(import, changed: {"1x" => {"id" => "1x"}}).to_json}, checksum: import.file.blob.checksum}
    assert_response :unprocessable_content
    assert_equal "number,name\nP1,\n", import.reload.data
  end

  test "refuses reordered rows" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,\nP2,\n")

    patch import_path(import), params: {import: {sheet: sheet_changes(import, order: ["2", "1"]).to_json}, checksum: import.file.blob.checksum}

    assert_response :unprocessable_content
    assert_equal ["Rows can't be reordered"], response.parsed_body["errors"]
    assert_equal "number,name\nP1,\nP2,\n", import.reload.data
  end

  test "accepts the result column of an import that ran" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP1,Phone\nP2,\n")
    import.test!

    patch import_path(import), params: {
      import: {sheet: sheet_changes(import, changed: {"2" => {"id" => "2", "result" => "x", "f__0" => "P2", "f__1" => "Tablet"}}).to_json},
      checksum: import.file.blob.checksum
    }

    assert_response :success
    assert_equal "number,name\nP1,Phone\nP2,Tablet\n", import.reload.data
  end

  test "runs a test import and an import in the background" do
    Arcie::Rails.inline_test_rows = 0
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Tablet\n")

    assert_enqueued_with(job: Arcie::ImportJob, args: [import, {test: true}]) do
      post dry_run_import_path(import)
    end
    assert_redirected_to import_path(import)
    assert_equal "testing", import.reload.status
    perform_enqueued_jobs
    assert_equal "test_passed", import.reload.status
    assert_nil Product.find_by(number: "P2")

    perform_enqueued_jobs do
      post perform_import_path(import)
    end
    assert_equal "imported", import.reload.status
    assert Product.find_by(number: "P2")
  ensure
    Arcie::Rails.inline_test_rows = 1000
  end

  test "shows the progress of a running import, and doesn't change it" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Tablet\nP3,Phone\n")
    import.update!(status: "importing", processed_count: 1)

    get import_path(import)
    assert_includes response.body, "1 of 2 rows"
    assert_includes response.body, %(id="arcie-stalled" hidden>)
    assert_includes response.body, "<turbo-cable-stream-source"
    refute_includes response.body, %(http-equiv="refresh")

    get progress_import_path(import)
    assert_equal({"running" => true, "processed_count" => 1}, response.parsed_body)
    refute_includes response.body, %(id="arcie-table")

    assert_no_enqueued_jobs do
      post dry_run_import_path(import)
    end
    assert_equal "This import is still running", flash[:alert]

    patch import_path(import), params: {import: {sheet: sheet_changes(import).to_json}, checksum: import.file.blob.checksum}
    assert_response :conflict
    assert_equal ["This import is still running"], response.parsed_body["errors"]
  end

  test "warns about a stalled import, and stops it" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Tablet\n")
    import.update!(status: "testing", job_id: "lost", heartbeat_at: 10.minutes.ago)

    get import_path(import)
    assert_includes response.body, %(id="arcie-stalled" >)
    assert_includes response.body, "No progress in the last 5 minutes"

    post stop_import_path(import)
    assert_redirected_to import_path(import)
    assert_equal "Stopped the test import, nothing was imported", flash[:notice]
    assert_equal "draft", import.reload.status
    assert_nil import.job_id
  end

  test "says so when the database can't stop a running import, as SQLite while it runs" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Tablet\n")
    import.update!(status: "importing", job_id: "running", heartbeat_at: Time.current)

    # Saving waits for the run's transaction, as on SQLite, until the database gives up
    busy = ->(_import) { raise ActiveRecord::StatementTimeout, "SQLite3::BusyException: database is locked" }
    Arcie::Import.set_callback(:save, :before, busy)
    begin
      post stop_import_path(import)
    ensure
      Arcie::Import.skip_callback(:save, :before, busy)
    end

    assert_redirected_to import_path(import)
    assert_equal "The import is still running, the database can't stop it meanwhile", flash[:alert]
    assert_equal "importing", import.reload.status
  end

  test "follows a running import without Turbo Streams" do
    import = Arcie::Import.create!(resource: "product", data: "number\nP2\n", status: "testing")
    Arcie::Rails.turbo_streams = false

    get import_path(import)

    assert_includes response.body, %(<arcie-progress data-url="/arcie/imports/#{import.id}/progress" data-location="/arcie/imports/#{import.id}">)
    refute_includes response.body, "<turbo-cable-stream-source"
  ensure
    Arcie::Rails.turbo_streams = :auto
  end

  test "retries failed rows in a new import" do
    import = Arcie::Import.create!(resource: "product", data: "number,name\nP2,Tablet\nP3,\n")
    import.import!

    assert_difference -> { Arcie::Import.count } do
      post retry_failed_import_path(import)
    end
    assert_equal "number,name\nP3,\n", Arcie::Import.recent.first.data
  end

  test "downloads and deletes an import" do
    import = Arcie::Import.create!(resource: "product", filename: "p.csv", data: "number\nP1\n")

    get import_path(import, format: :csv)
    follow_storage_redirects
    assert_equal "number\nP1\n", response.body
    assert_match(/filename="p.csv"/, response.headers["Content-Disposition"])

    delete import_path(import)
    assert_redirected_to imports_path
    refute Arcie::Import.exists?(import.id)
  end

  test "lists recent exports, and the tables to export" do
    get exports_path
    assert_response :success
    assert_includes response.body, "Recent exports"
    assert_select "a[href=?]", new_export_path

    get new_export_path
    assert_response :success
    assert_includes response.body, "Sales orders"
    assert_select "td.num", text: "1"
  end

  test "the exports table's user column selects the user's name" do
    user = User.create!(first_name: "Ada", last_name: "Lovelace")
    Arcie::Export.create!(resource: "product", user: user)

    assert_equal "Ada Lovelace", Arcie::ExportsTable.new.selected_scope.first[:user]
  end

  test "exports a table in the background" do
    assert_enqueued_with(job: Arcie::ExportJob) do
      post exports_path, params: {export: {resource: "product"}}
    end
    export = Arcie::Export.recent.first
    assert_redirected_to export_path(export)

    get export_path(export)
    assert_includes response.body, "Exporting"
    refute_includes response.body, "Download CSV"

    perform_enqueued_jobs
    get export_path(export)
    assert_includes response.body, "Download CSV"

    get export_path(export, format: :csv)
    follow_storage_redirects
    assert_equal "name,number,price_cents\nPhone,P1,\n", response.body
    assert_match(/filename="product-\d{8}-\d{6}.csv"/, response.headers["Content-Disposition"])
  end

  test "an export's CSV is not found before it's written" do
    export = Arcie::Export.create!(resource: "product", status: "exporting")

    get export_path(export, format: :csv)

    assert_response :not_found
  end

  test "a failed export shows its error" do
    export = Arcie::Export.create!(resource: "product", status: "export_failed", error_message: "The disk is full")

    get export_path(export)

    assert_includes response.body, "The disk is full"
    assert_includes response.body, "Delete"
    refute_includes response.body, "Download CSV"
  end

  test "an export of an unknown table is not made" do
    assert_no_difference -> { Arcie::Export.count } do
      post exports_path, params: {export: {resource: "nonsense"}}
    end

    assert_redirected_to new_export_path
  end

  test "an export of a table that is no longer importable can be shown and deleted" do
    export = Arcie::Export.create!(resource: "product", status: "exported")
    export.update_columns(resource: "gone")

    get export_path(export)
    assert_response :success
    assert_includes response.body, "gone"

    get exports_path
    assert_response :success

    assert_difference -> { Arcie::Export.count }, -1 do
      delete export_path(export)
    end
  end

  test "an export_failed export's CSV is not found" do
    export = Arcie::Export.create!(resource: "product", status: "export_failed", error_message: "boom")

    get export_path(export, format: :csv)

    assert_response :not_found
  end

  test "the export progress partial of an empty table" do
    export = Arcie::Export.create!(resource: "product", status: "exporting", records_count: 0, processed_count: 0)

    html = Arcie::ApplicationController.render(partial: "arcie/exports/progress", locals: {export: export, processed: 0})

    assert_includes html, "0 of 0 records"
  end

  test "progress answers whether an export is running" do
    export = Arcie::Export.create!(resource: "product", status: "exporting", processed_count: 0)

    get progress_export_path(export)

    assert_equal({"running" => true, "processed_count" => 0}, response.parsed_body)
  end

  test "deletes an export" do
    export = Arcie::Export.create!(resource: "product", status: "exporting")

    delete export_path(export)

    assert_redirected_to exports_path
    refute Arcie::Export.exists?(export.id)
  end

  test "edits an export as an import" do
    export = Arcie::Export.create!(resource: "product")
    export.start!
    perform_enqueued_jobs

    assert_difference -> { Arcie::Import.count } do
      post imports_path, params: {import: {resource: "product"}, export_id: export.id}
    end
    import = Arcie::Import.recent.first
    assert_redirected_to import_path(import)
    assert_equal "name,number,price_cents\nPhone,P1,\n", import.data
    assert export.reload.file.attached?
  end

  test "an import made from an export keeps its file when the export is deleted, and is of the export's table" do
    export = Arcie::Export.create!(resource: "product")
    export.start!
    perform_enqueued_jobs

    post imports_path, params: {import: {resource: "account"}, export_id: export.id}
    import = Arcie::Import.recent.first
    assert_equal "product", import.resource

    delete export_path(export)
    perform_enqueued_jobs
    assert_equal "name,number,price_cents\nPhone,P1,\n", import.reload.data
  end

  test "another owner's export can't be edited as an import" do
    other = Arcie::Export.create!(resource: "product", owner: Account.create!(name: "Other"))
    other.start!
    perform_enqueued_jobs
    owner = @account
    Arcie::Rails.current_owner = -> { owner }

    assert_no_difference -> { Arcie::Import.count } do
      post imports_path, params: {import: {resource: "product"}, export_id: other.id}
    end
    assert_response :not_found
  ensure
    Arcie::Rails.current_owner = nil
  end

  test "another owner's export is not found" do
    other = Arcie::Export.create!(resource: "product", owner: Account.create!(name: "Other"))
    owner = @account
    Arcie::Rails.current_owner = -> { owner }

    get export_path(other)
    assert_response :not_found
    get export_path(other, format: :csv)
    assert_response :not_found
    delete export_path(other)
    assert_response :not_found
    assert Arcie::Export.exists?(other.id)
  ensure
    Arcie::Rails.current_owner = nil
  end

  private

  def sgid
    @sgid ||= @account.to_sgid(for: "arcie").to_s
  end

  # A file is downloaded from storage: through Active Storage's redirect, to the service's
  def follow_storage_redirects
    follow_redirect! while response.redirect?
  end

  def sheet_config
    JSON.parse(css_select("mensa-sheet script[type='application/json']").first.text)
  end

  # What the sheet submits with submit: :changes
  def sheet_changes(import, columns: nil, changed: {}, added: [], removed: [], order: nil)
    {columns: columns || import.sheet_columns, changed: changed, added: added, removed: removed, order: order}
  end

  # The sheet's response, a JSON object a line
  def sheet_lines
    response.body.each_line.map { |line| JSON.parse(line) }
  end

  def sheet_rows
    sheet_lines.flat_map { |line| line["rows"] || [] }
  end

  def sheet_errors
    sheet_lines.reduce({}) { |errors, line| errors.merge(line["errors"] || {}) }
  end
end

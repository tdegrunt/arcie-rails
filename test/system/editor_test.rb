require "application_system_test_case"

# The editor on the import's page: Mensa's sheet in a form of the engine's, saved with Save or
# Save & test. The import's sheet has the result column (0), then number (1), name (2) and colour (3).
class EditorTest < ApplicationSystemTestCase
  RELOAD_AFTER_CHANGES_WHILE_SAVING = "Changes you made while saving weren't saved: make them again after the page reloads. Reload now?"

  include ActiveJob::TestHelper
  include Arcie::Rails::Engine.routes.url_helpers

  setup do
    @import = Arcie::Import.create!(resource: "product", filename: "products.csv", data: "number,name,colour\nP1,Phone,red\nP2,,blue\n")
    @import.test!
  end

  test "edit current data opens the sheet once exported" do
    Product.create!(name: "Phone", number: "P1")
    visit "/arcie/imports/new"
    select "Products", from: "arcie-resource"
    click_button "Edit current data"

    assert_text "Exporting"
    assert_no_selector ".mensa-sheet"

    perform_enqueued_jobs
    visit current_path
    assert_selector ".mensa-sheet"
    assert_text "Phone"
  end

  test "edits a cell and saves" do
    visit_import

    cell(0, 2).click
    type "Phone X", :enter
    assert_text "Unsaved changes"
    click_button "Save"

    # Saved, the results are gone: the page shows the import again without them
    assert_no_selector ".mensa-sheet th", text: "Result"
    assert_cell 0, 1, "Phone X"
    assert_no_text "Unsaved changes"
    assert_equal "number,name,colour\nP1,Phone X,red\nP2,,blue\n", @import.reload.data
  end

  test "adds a row, deletes another and saves them" do
    visit_import

    # Typing in the empty row below the last adds a row
    cell(2, 1).click
    type "P3", :tab, "Watch", :enter
    open_row_menu 0
    within(".mensa-sheet__menu") { click_button "Delete rows" }
    assert_cell 0, 1, "P2"
    assert_text "Unsaved changes"
    click_button "Save"

    assert_no_selector ".mensa-sheet th", text: "Result"
    assert_no_text "Unsaved changes"
    assert_cell 1, 0, "P3"
    assert_equal "number,name,colour\nP2,,blue\nP3,Watch,\n", @import.reload.data
  end

  test "a failed row is red and shows its result, and the errors filter shows only it" do
    visit_import

    assert_cell 0, 0, "Inserted"
    assert_cell 1, 0, "Name can't be blank"
    assert_selector ".mensa-sheet tr.mensa-sheet__row--error", count: 1
    assert_selector ".mensa-sheet tr.mensa-sheet__row--error td[data-row='1']", minimum: 1
    assert_selector ".mensa-sheet td.mensa-sheet__cell--error[data-row='1'][data-col='2']"

    click_button "Rows with errors"

    assert_selector ".mensa-sheet [role='grid'][aria-rowcount='3']"
    assert_equal %w[2], row_labels
    assert_cell 0, 1, "P2"
  end

  test "a column that isn't imported is struck through, and renaming it to an importer header unstrikes it" do
    visit_import

    assert_selector ".mensa-sheet th.arcie-col-ignored[data-col='3'][title='Not imported']"
    assert_selector ".mensa-sheet td.arcie-col-ignored[data-col='3']", minimum: 2
    assert_selector ".mensa-sheet .arcie-col-ignored[data-col='3']", minimum: 3
    assert_selector ".mensa-sheet th[data-col='2'][title='name']"
    assert_no_selector ".mensa-sheet .arcie-col-ignored:not([data-col='3'])"
    assert_includes evaluate_script("getComputedStyle(document.querySelector(\".mensa-sheet td[data-row='0'][data-col='3']\")).textDecorationLine"), "line-through"

    # A non-breaking space is no space to the importer: "pricecents"
    rename_column 3, "Price\u00a0Cents"
    assert_selector ".mensa-sheet th.arcie-col-ignored[data-col='3'][title='Not imported']"

    rename_column 3, "Price Cents"

    assert_no_selector ".mensa-sheet .arcie-col-ignored"
    assert_selector ".mensa-sheet th[data-col='3'][title='price_cents']"
    refute_includes evaluate_script("getComputedStyle(document.querySelector(\".mensa-sheet td[data-row='0'][data-col='3']\")).textDecorationLine"), "line-through"
  end

  test "a failed save keeps the edits" do
    visit_import

    cell(0, 2).click
    type "Phone X", :enter
    assert_text "Unsaved changes"
    # Changed meanwhile, as in another window
    @import.update!(data: "number,name,colour\nP9,Other,green\n")

    accept_alert(/changed since you opened it/) { click_button "Save" }

    assert_button "Save", exact_text: true, disabled: false
    assert_button "Save & test", exact_text: true, disabled: false
    assert_cell 0, 2, "Phone X"
    assert_text "Unsaved changes"
    assert_equal "number,name,colour\nP9,Other,green\n", @import.reload.data
  end

  test "a save that fails right after typing marks the edits unsaved" do
    visit_import
    @import.update!(data: "number,name,colour\nP9,Other,green\n")

    cell(0, 2).click
    type "Phone X", :enter
    # At once, before the sheet tells its input changed
    accept_alert(/changed since you opened it/) { click_button "Save" }

    assert_text "Unsaved changes"
    assert_cell 0, 2, "Phone X"
  end

  test "changes made while saving aren't dropped silently" do
    visit_import
    slow_saves

    cell(0, 2).click
    type "Phone X", :enter
    dismiss_confirm(RELOAD_AFTER_CHANGES_WHILE_SAVING) do
      click_button "Save"
      cell(1, 2).click
      type "Tablet", :enter
    end

    # Kept to copy, but saved no more: the file changed with the save
    assert_text "Saved; reload to keep editing"
    assert_no_text "Unsaved changes"
    assert_cell 1, 2, "Tablet"
    assert_button "Save", exact_text: true, disabled: true
    assert_button "Save & test", exact_text: true, disabled: true
    assert_equal "number,name,colour\nP1,Phone X,red\nP2,,blue\n", @import.reload.data
    # Leaving still asks
    assert evaluate_script("!!document.querySelector('form[data-arcie-editor][data-arcie-unsaved]')")
    dismiss_confirm("You have unsaved changes, they will not be used. Continue?") { click_button "Test import" }
    assert_cell 1, 2, "Tablet"
  end

  test "a cell still being typed in when the save is done isn't dropped silently" do
    visit_import
    slow_saves

    cell(0, 2).click
    type "Phone X", :enter
    dismiss_confirm(RELOAD_AFTER_CHANGES_WHILE_SAVING) do
      click_button "Save"
      # Typed and not left: the cell's field is still open when the save answers
      cell(1, 2).click
      type "Tablet"
    end

    assert_text "Saved; reload to keep editing"
    assert_cell 1, 2, "Tablet"
    assert_equal "number,name,colour\nP1,Phone X,red\nP2,,blue\n", @import.reload.data
  end

  test "saving before the rows have loaded says so and sends nothing" do
    loaded = Queue.new
    with_import_hook(:before_sheet_json, ->(_import) { loaded.pop }) do
      visit import_path(@import)
      assert_selector ".mensa-sheet[aria-busy='true']"

      accept_alert("The rows are still loading: save once they're shown.") { click_button "Save" }

      assert_button "Save", exact_text: true, disabled: false
      assert_no_text "Unsaved changes"
      loaded << true
      assert_cell 0, 1, "P1"
    end
    assert_equal "test_failed", @import.reload.status
  ensure
    loaded << true
  end

  test "saves while rows are still loading" do
    @import.update!(data: "number,name,colour\n" + (1..3000).map { |n| "P#{n},Name #{n},red\n" }.join)
    held = Queue.new
    with_import_hook(:before_sheet_slice, ->(_import, _line) { held.pop }) do
      visit import_path(@import)
      # The first 100 rows are shown, the other 2,900 are held back
      assert_cell 0, 1, "P1"
      assert_selector ".mensa-sheet__progress", text: "Loading rows"

      cell(0, 1).click
      type "Phone X", :enter
      assert_text "Unsaved changes"
      click_button "Save"
      assert_no_text "Unsaved changes"
      held << true
    end

    lines = @import.reload.data.lines
    assert_equal 3001, lines.size
    assert_equal "Phone X,Name 1,red\n", lines[1]
    assert_equal "P3000,Name 3000,red\n", lines.last
  ensure
    held << true
  end

  test "saving when the rows didn't load says so and sends nothing" do
    with_import_hook(:before_sheet_json, ->(_import) { raise "The file is gone" }) do
      visit import_path(@import)
      assert_selector ".mensa-sheet__loading", text: "The rows couldn't be loaded"
    end

    accept_alert("The rows couldn't be loaded: reload the page to edit the import.") { click_button "Save & test" }

    assert_button "Save & test", exact_text: true, disabled: false
    assert_no_text "Unsaved changes"
    assert_equal "test_failed", @import.reload.status
  end

  test "reloading after changes made while saving shows the import as saved" do
    visit_import
    slow_saves

    cell(0, 2).click
    type "Phone X", :enter
    accept_confirm(RELOAD_AFTER_CHANGES_WHILE_SAVING) do
      click_button "Save"
      cell(1, 2).click
      type "Tablet", :enter
    end

    assert_no_selector ".mensa-sheet th", text: "Result"
    assert_cell 1, 1, ""
    assert_no_text "Unsaved changes"
    assert_equal "number,name,colour\nP1,Phone X,red\nP2,,blue\n", @import.reload.data
  end

  test "another form of the page asks first while there are unsaved changes" do
    visit_import

    cell(0, 2).click
    type "Phone X", :enter
    assert_text "Unsaved changes"

    dismiss_confirm("You have unsaved changes, they will not be used. Continue?") { click_button "Test import" }
    assert_text "Unsaved changes"
    assert_cell 0, 2, "Phone X"

    accept_confirm("You have unsaved changes, they will not be used. Continue?") { click_button "Test import" }
    assert_no_text "Unsaved changes"
    assert_cell 0, 2, "Phone"
    assert_equal "number,name,colour\nP1,Phone,red\nP2,,blue\n", @import.reload.data
  end

  test "Save & test tests" do
    visit_import

    cell(1, 2).click
    type "Tablet", :enter
    click_button "Save & test"

    assert_cell 1, 0, "Inserted"
    assert_no_selector ".mensa-sheet tr.mensa-sheet__row--error"
    assert_equal "test_passed", @import.reload.status
  end

  private

  def visit_import
    visit import_path(@import)
    assert_cell 0, 1, "P1"
  end

  def default_url_options
    {script_name: "/arcie"}
  end

  # The save's request takes a while, as a Save & test of a large file
  def slow_saves
    execute_script(<<~JS)
      const fetch = window.fetch
      window.fetch = (...args) => new Promise((resolve) => setTimeout(resolve, 1500)).then(() => fetch(...args))
    JS
  end

  def open_row_menu(row)
    number = find(".mensa-sheet th[data-row='#{row}']")
    number.hover
    number.find(".mensa-sheet__menu-button").click
    assert_selector ".mensa-sheet__menu[role='menu']"
  end

  def rename_column(col, label)
    find(".mensa-sheet th[data-col='#{col}']").double_click
    field = find(".mensa-sheet th[data-col='#{col}'] input")
    field.fill_in with: label
    field.send_keys :enter
    assert_no_selector ".mensa-sheet th input"
  end

  def row_labels
    all(".mensa-sheet .mensa-sheet__row-label").map(&:text)
  end

  def cell(row, col)
    find(".mensa-sheet td[data-row='#{row}'][data-col='#{col}']")
  end

  def assert_cell(row, col, text)
    assert_selector ".mensa-sheet td[data-row='#{row}'][data-col='#{col}']", exact_text: text
  end

  def type(*keys)
    page.driver.browser.switch_to.active_element.send_keys(*keys)
  end
end

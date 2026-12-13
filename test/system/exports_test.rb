require "application_system_test_case"

# Exporting a table: started from the list of exports, followed on the export's page. A system test
# can't rely on Turbo Streams reaching the browser, so the job is run and the page reloaded.
class ExportsTest < ApplicationSystemTestCase
  include ActiveJob::TestHelper
  include Arcie::Rails::Engine.routes.url_helpers

  setup do
    Product.create!(name: "Phone", number: "P1")
  end

  test "exports a table and downloads it" do
    visit "/arcie/exports"
    within(".arcie-title-row") { click_link "New export" }
    find("td", text: "Products", exact_text: true).find(:xpath, "..").click_button("Export")

    assert_text "Exporting"
    assert_no_link "Download CSV"

    perform_enqueued_jobs
    visit current_path
    assert_link "Download CSV"

    visit "/arcie/exports"
    assert_selector ".arcie-mensa", text: "Products"
  end
end

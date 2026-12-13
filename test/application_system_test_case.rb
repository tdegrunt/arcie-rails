require "test_helper"

# Firefox in the environment's Selenium container (SELENIUM_URL), visiting the test server in the
# app container (CAPYBARA_APP_HOST). HEADLESS=0 shows the browser, with a Selenium that can.
class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  class << self
    def setup_browser
      headless = !ENV.fetch("HEADLESS", "1").in?(%w[n 0 no false])

      driven_by :selenium, using: (headless ? :headless_firefox : :firefox), options: {
        browser: :remote,
        url: ENV["SELENIUM_URL"]
      } do |driver|
        driver.add_preference("layout.css.prefers-color-scheme.content-override", 1)
      end

      Capybara.javascript_driver = :selenium
      Capybara.default_max_wait_time = 10
      Capybara.server = :puma, {Silent: true, Threads: "0:10", queue_requests: false}
      Capybara.server_port = 3100
      Capybara.server_host = "0.0.0.0"
      Capybara.app_host = ENV.fetch("CAPYBARA_APP_HOST", "http://app.arcie-rails.orb.local")
      Rails.application.routes.default_url_options[:host] = Capybara.app_host
      Rails.application.routes.default_url_options[:port] = Capybara.server_port
    end
  end

  setup_browser
end

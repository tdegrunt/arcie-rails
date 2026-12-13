source "https://rubygems.org"

gemspec

gem "rails", ">= 7.1"
# The databases the tests run on (`rake test:all`); the gem itself brings no driver
gem "pg"
gem "trilogy"
gem "sqlite3"
gem "puma"
gem "minitest", "~> 5.0"
gem "rake"
gem "debug"
gem "standard"

# The editor is a Mensa sheet; the demo app shows recent imports in a Mensa table
gem "mensa"
# Mensa's tables use Tailwind 3
gem "tailwindcss-rails", "~> 3.3"

group :test do
  gem "capybara"
  gem "selenium-webdriver"
end

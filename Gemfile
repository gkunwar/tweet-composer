source "https://rubygems.org"

ruby ">= 3.2"

gem "sinatra", "~> 4.2"
gem "rack-session", "~> 2.1"
gem "puma", ">= 6"
gem "rackup", "~> 2.3"
gem "sequel", "~> 5.100"
gem "sqlite3", "~> 2.0", force_ruby_platform: true # prebuilt binaries can miss the local Ruby ABI
gem "anthropic", "~> 2.3"
gem "dotenv", "~> 3.0"
gem "tzinfo", "~> 2.0"
gem "mail", "~> 2.8"
gem "rake", "~> 13.0"

group :production do
  gem "pg", "~> 1.5"
end

group :test do
  gem "minitest", ">= 5.25"
  gem "rack-test", "~> 2.2"
  gem "webmock", "~> 3.0"
end

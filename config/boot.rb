ENV["RACK_ENV"] ||= "development"

require "bundler/setup"
require "dotenv"
Dotenv.load(".env.#{ENV["RACK_ENV"]}", ".env") unless ENV["RACK_ENV"] == "test"

require "json"
require "logger"
require "securerandom"
require "sequel"

require_relative "../lib/cadence/config"

Sequel.default_timezone = :utc
Sequel.extension :migration

module Cadence
  def self.db
    @db ||= Sequel.connect(Config.database_url, max_connections: 10).tap do |db|
      db.run("PRAGMA foreign_keys = ON") if db.adapter_scheme == :sqlite
    end
  end

  def self.logger
    @logger ||= Logger.new($stdout).tap do |l|
      l.level = ENV["RACK_ENV"] == "test" ? Logger::WARN : Logger::INFO
      # One JSON object per line, so publish attempts are easy to query.
      l.formatter = proc do |sev, time, _prog, msg|
        payload = msg.is_a?(Hash) ? msg : { msg: msg.to_s }
        JSON.generate({ ts: time.utc.iso8601(3), level: sev }.merge(payload)) + "\n"
      end
    end
  end

  def self.migrate!
    Sequel::Migrator.run(db, File.expand_path("../db/migrations", __dir__))
  end
end

Cadence.db
Cadence.migrate! if ENV["RACK_ENV"] != "production" || ENV["AUTO_MIGRATE"] == "1"

Dir[File.expand_path("../lib/cadence/*.rb", __dir__)].sort.each { |f| require f }

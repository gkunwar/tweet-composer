require "base64"

module Cadence
  # All settings come from the environment so secrets stay on the server.
  module Config
    module_function

    def env = ENV.fetch("RACK_ENV", "development")
    def production? = env == "production"
    def test? = env == "test"

    # HTTPS redirect, HSTS and secure cookies. On by default in production;
    # FORCE_SSL=0 allows plain-HTTP access (e.g. http://<server-ip>:9292).
    def force_ssl? = production? && ENV.fetch("FORCE_SSL", "1") != "0"

    def app_url = ENV.fetch("APP_URL", "http://localhost:9292").chomp("/")
    def database_url = ENV.fetch("DATABASE_URL", "sqlite://db/#{env}.sqlite3")
    def storage_dir = ENV.fetch("STORAGE_DIR", "storage/uploads")

    def session_secret
      ENV["SESSION_SECRET"].to_s.empty? ? dev_only("SESSION_SECRET", SecureRandom.hex(64)) : ENV["SESSION_SECRET"]
    end

    def encryption_key
      raw = ENV["TOKEN_ENCRYPTION_KEY"].to_s
      return dev_only("TOKEN_ENCRYPTION_KEY", "0" * 32) if raw.empty?
      key = Base64.strict_decode64(raw)
      raise "TOKEN_ENCRYPTION_KEY must decode to 32 bytes" unless key.bytesize == 32
      key
    end

    def cron_secret = ENV["CRON_SECRET"].to_s

    def draft_model = ENV.fetch("DRAFT_MODEL", "claude-sonnet-5")
    def refine_model = ENV.fetch("REFINE_MODEL", "claude-haiku-4-5")

    def x_client_id = ENV["X_CLIENT_ID"].to_s
    def x_client_secret = ENV["X_CLIENT_SECRET"].to_s
    def x_redirect_uri = "#{app_url}/api/x/callback"

    def google_client_id = ENV["GOOGLE_CLIENT_ID"].to_s
    def google_client_secret = ENV["GOOGLE_CLIENT_SECRET"].to_s
    def google_enabled? = !google_client_id.empty? && !google_client_secret.empty?

    def mail_from = ENV.fetch("MAIL_FROM", "Cadence <no-reply@example.com>")
    def alert_email = ENV["ALERT_EMAIL"].to_s

    def daily_generation_limit = Integer(ENV.fetch("DAILY_GENERATION_LIMIT", 30))
    def daily_refine_limit = Integer(ENV.fetch("DAILY_REFINE_LIMIT", 100))
    def missed_window_hours = Float(ENV.fetch("MISSED_WINDOW_HOURS", 12))

    def dev_only(name, fallback)
      raise "#{name} must be set in production" if production?
      fallback
    end
  end
end

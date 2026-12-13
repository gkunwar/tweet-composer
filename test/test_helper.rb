ENV["RACK_ENV"] = "test"
require "fileutils"
require "base64"
FileUtils.mkdir_p("tmp")
FileUtils.rm_f(Dir["tmp/test.sqlite3*"])
ENV["DATABASE_URL"] = "sqlite://tmp/test.sqlite3"
ENV["STORAGE_DIR"] = "tmp/test_uploads"
ENV["CRON_SECRET"] = "cron-secret"
ENV["X_CLIENT_ID"] = "client-id"
ENV["X_CLIENT_SECRET"] = "client-secret"

ENV["TOKEN_ENCRYPTION_KEY"] = Base64.strict_encode64("k" * 32)

require_relative "../app"
require "minitest/autorun"
require "rack/test"
require "webmock/minitest"

WebMock.disable_net_connect!

module Fixtures
  X = "https://api.x.com/2"

  def setup
    super
    Mail::TestMailer.deliveries.clear
    Cadence::Alerts.last_alert_at = nil
    %i[publish_attempts generations posts media x_accounts login_tokens users].each { Cadence.db[_1].delete }
  end

  def make_user(email: "me@example.com", connected: true)
    user = Cadence::User.create(email: email, timezone: "America/New_York", onboarded: true, created_at: Time.now.utc)
    if connected
      acct = Cadence::XAccount.new(user_id: user.id, x_user_id: "42", handle: "me", status: "connected",
                                   token_expires_at: Time.now.utc + 3600, created_at: Time.now.utc)
      acct.access_token = "access-1"
      acct.refresh_token = "refresh-1"
      acct.save
    end
    user
  end

  def make_post(user, at: Time.now.utc - 30, status: "scheduled", text: "Hello world", **extra)
    Cadence::Post.create({ user_id: user.id, text: text, status: status, scheduled_at: at, created_at: Time.now.utc }.merge(extra))
  end

  def stub_create_post(id: "1001", status: 201, body: nil)
    stub_request(:post, "#{X}/tweets").to_return(
      status: status, headers: { "Content-Type" => "application/json" },
      body: JSON.generate(body || { data: { id: id, text: "x" } })
    )
  end

  def stub_timeline(texts)
    stub_request(:get, %r{#{X}/users/42/tweets}).to_return(
      status: 200, headers: { "Content-Type" => "application/json" },
      body: JSON.generate(data: texts.each_with_index.map { |t, i| { id: "old-#{i}", text: t } })
    )
  end
end

# Stands in for Anthropic::Client: returns queued JSON payloads in order.
class FakeClaude
  Block = Struct.new(:type, :text)
  Message = Struct.new(:content, :stop_reason)

  attr_reader :requests

  def initialize(*responses)
    @responses = responses
    @requests = []
  end

  def messages = self

  def create(**params)
    @requests << params
    r = @responses.shift or raise "FakeClaude: no response queued"
    return Message.new([], :refusal) if r == :refusal
    Message.new([Block.new(:text, r.is_a?(String) ? r : JSON.generate(r))], :end_turn)
  end
end

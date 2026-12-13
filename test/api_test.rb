require_relative "test_helper"

class ApiTest < Minitest::Test
  include Fixtures
  include Rack::Test::Methods

  def app = Cadence::App

  def teardown
    Cadence::DraftWriter.client = nil
    super
  end

  # Signs in through the real magic-link flow and returns the CSRF token.
  def sign_in(email = "me@example.com")
    get "/login"
    csrf = last_request.env["rack.session"][:csrf]
    post "/auth/magic", email: email, tz: "Asia/Kathmandu", csrf: csrf
    link = Mail::TestMailer.deliveries.last.body.to_s[%r{/auth/magic/\S+}]
    get link
    @csrf = last_request.env["rack.session"][:csrf]
  end

  def api(method, path, body = nil)
    header "X-CSRF-Token", @csrf
    header "Content-Type", "application/json"
    send(method, path, body && JSON.generate(body))
    JSON.parse(last_response.body) rescue {}
  end

  def user = Cadence::User.first(email: "me@example.com")

  def connect_x
    acct = Cadence::XAccount.new(user_id: user.id, x_user_id: "42", handle: "me", status: "connected",
                                 token_expires_at: Time.now.utc + 3600, created_at: Time.now.utc)
    acct.access_token = "SECRET-ACCESS"
    acct.refresh_token = "SECRET-REFRESH"
    acct.save
  end

  def test_magic_link_signs_in_once
    sign_in
    assert_equal "/onboarding", URI(last_response.location).path
    assert_equal "Asia/Kathmandu", user.timezone
    link = Mail::TestMailer.deliveries.last.body.to_s[%r{/auth/magic/\S+}]
    get link
    assert_match(/expired or was already used/, last_response.body)
  end

  def test_requires_login_and_csrf
    post "/api/drafts/generate", "{}", "CONTENT_TYPE" => "application/json"
    assert_equal 403, last_response.status
    sign_in
    header "X-CSRF-Token", "wrong"
    post "/api/posts", "{}", "CONTENT_TYPE" => "application/json"
    assert_equal 403, last_response.status
  end

  def test_generate_drafts_and_rate_limit
    sign_in
    Cadence::DraftWriter.client = FakeClaude.new(*Array.new(3) { { drafts: [{ angle: "A", text: "Shipped it 🚀" }] } })
    res = api(:post, "/api/drafts/generate", { context: "shipped dark mode", mood: "Hyped", length: "short" })
    assert_equal 200, last_response.status
    assert_equal "Shipped it 🚀", res["drafts"][0]["text"]
    assert_equal 1, Cadence::Generation.count

    ENV["DAILY_GENERATION_LIMIT"] = "1"
    res = api(:post, "/api/drafts/generate", { context: "again", mood: "Hyped" })
    assert_equal 429, last_response.status
    assert_match(/used all 1 draft generations/, res["error"])
  ensure
    ENV.delete("DAILY_GENERATION_LIMIT")
  end

  def test_generate_validates_context
    sign_in
    api(:post, "/api/drafts/generate", { context: "" })
    assert_equal 422, last_response.status
    api(:post, "/api/drafts/generate", { context: "x" * 4001 })
    assert_equal 422, last_response.status
  end

  def test_post_now_publishes_and_hides_tokens
    sign_in
    connect_x
    stub_create_post(id: "777")
    res = api(:post, "/api/posts", { text: "Hello X", mode: "now", mood: "Chill" })
    assert_equal 201, last_response.status
    assert_equal "posted", res["post"]["status"]
    assert_equal "https://x.com/me/status/777", res["post"]["x_url"]
    refute_match(/SECRET/, last_response.body)
    get "/settings"
    refute_match(/SECRET/, last_response.body)
  end

  def test_rejects_over_280_and_past_times
    sign_in
    connect_x
    res = api(:post, "/api/posts", { text: "a" * 281, mode: "now" })
    assert_equal 422, last_response.status
    assert_match(/over 280/, res["error"])
    res = api(:post, "/api/posts", { text: "hi", mode: "schedule", scheduled_at: "2001-01-01T00:00:00Z" })
    assert_equal 422, last_response.status
    assert_match(/already passed/, res["error"])
  end

  def test_requires_connected_x
    sign_in
    res = api(:post, "/api/posts", { text: "hi", mode: "now" })
    assert_equal 409, last_response.status
    assert_equal "x_not_connected", res["code"]
  end

  def test_schedule_edit_cancel_flow
    sign_in
    connect_x
    at = (Time.now.utc + 7200).iso8601
    res = api(:post, "/api/posts", { text: "Later", mode: "schedule", scheduled_at: at })
    assert_equal 201, last_response.status
    assert_match(/Scheduled for/, res["message"])
    id = res["post"]["id"]

    res = api(:patch, "/api/posts/#{id}", { text: "Later, edited", scheduled_local: "2031-05-01T09:00" })
    assert_equal 200, last_response.status
    assert_equal "Later, edited", res["post"]["text"]
    assert_equal "2031-05-01T03:15:00Z", res["post"]["scheduled_at"] # Kathmandu is UTC+5:45

    list = api(:get, "/api/posts?status=scheduled")
    assert_equal [id], list["posts"].map { _1["id"] }

    api(:delete, "/api/posts/#{id}")
    assert_equal "cancelled", Cadence::Post[id].status
    stub_create_post
    Cadence::Publisher.run(now: Time.utc(2031, 5, 2))
    assert_not_requested(:post, "#{X}/tweets")
  end

  def test_edit_while_publishing_is_rejected
    sign_in
    post = make_post(user, status: "publishing", at: Time.now.utc + 60)
    res = api(:patch, "/api/posts/#{post.id}", { text: "changed" })
    assert_equal 409, last_response.status
    assert_equal "This post is already publishing.", res["error"]
  end

  def test_cannot_touch_other_users_posts
    other = make_user(email: "other@example.com")
    theirs = make_post(other, at: Time.now.utc + 3600)
    sign_in
    api(:delete, "/api/posts/#{theirs.id}")
    assert_equal 404, last_response.status
    assert_empty api(:get, "/api/posts")["posts"]
  end

  def test_media_upload_validates_type_and_size
    sign_in
    header "X-CSRF-Token", @csrf
    png = "\x89PNG\r\n\x1A\n".b + "\0\0\0\rIHDR".b + [640, 480].pack("NN") + "\0" * 20
    post "/api/media", image: Rack::Test::UploadedFile.new(StringIO.new(png), "image/png", original_filename: "a.png")
    assert_equal 201, last_response.status
    body = JSON.parse(last_response.body)
    assert_equal [640, 480], [body["width"], body["height"]]
    get body["url"]
    assert_equal "image/png", last_response.content_type

    post "/api/media", image: Rack::Test::UploadedFile.new(StringIO.new("hello"), "image/png", original_filename: "x.png")
    assert_equal 422, last_response.status
    post "/api/media", image: Rack::Test::UploadedFile.new(StringIO.new(png + "\0" * 5_300_000), "image/png", original_filename: "big.png")
    assert_match(/5 MB or smaller/, JSON.parse(last_response.body)["error"])
  end

  def test_disconnect_revokes_and_pauses
    sign_in
    connect_x
    scheduled = make_post(user, at: Time.now.utc + 3600)
    stub_request(:post, "#{X}/oauth2/revoke").to_return(status: 200, body: "{}")
    api(:post, "/api/x/disconnect")
    assert_requested(:post, "#{X}/oauth2/revoke", times: 2)
    assert_nil user.x_account
    assert_equal "account_disconnected", scheduled.refresh.last_error
  end

  def test_cron_endpoint_needs_secret
    post "/api/cron/publish"
    assert_equal 401, last_response.status
    header "Authorization", "Bearer cron-secret"
    post "/api/cron/publish"
    assert_equal 200, last_response.status
  end

  def test_delete_account_removes_everything
    sign_in
    connect_x
    make_post(user)
    stub_request(:post, "#{X}/oauth2/revoke").to_return(status: 200, body: "{}")
    header "X-CSRF-Token", @csrf
    post "/account/delete", confirm: "DELETE"
    assert_nil user
    assert_equal 0, Cadence::Post.count
    assert_equal 0, Cadence::XAccount.count
  end

  def test_pages_render
    sign_in
    %w[/compose /queue /settings /onboarding].each do |path|
      get path
      assert_equal 200, last_response.status, path
    end
  end
end

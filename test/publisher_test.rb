require_relative "test_helper"

class PublisherTest < Minitest::Test
  include Fixtures
  P = Cadence::Publisher

  def test_publishes_due_post
    user = make_user
    post = make_post(user)
    make_post(user, at: Time.now.utc + 3600, text: "later")
    stub_create_post(id: "555")
    stats = P.run
    assert_equal 1, stats[:posted]
    post.refresh
    assert_equal "posted", post.status
    assert_equal "555", post.x_post_id
    assert_equal "https://x.com/me/status/555", post.x_url
    assert_requested(:post, "#{X}/tweets", times: 1) { |r| JSON.parse(r.body)["text"] == "Hello world" }
  end

  def test_claim_is_exclusive
    post = make_post(make_user)
    assert P.new.claim(post.id, from: "scheduled")
    refute P.new.claim(post.id, from: "scheduled")
  end

  def test_overlapping_runs_post_once
    make_post(make_user)
    stub_create_post
    [Thread.new { P.run }, Thread.new { P.run }].each(&:join)
    assert_requested(:post, "#{X}/tweets", times: 1)
  end

  def test_cancelled_post_never_publishes
    make_post(make_user, status: "cancelled")
    stub_create_post
    P.run
    assert_not_requested(:post, "#{X}/tweets")
  end

  def test_attaches_media
    user = make_user
    path = Cadence::Storage.write("#{user.id}/a.png", "\x89PNG\r\n\x1A\n".b + "\0" * 16)
    media = Cadence::Media.create(user_id: user.id, storage_path: path, mime_type: "image/png", size_bytes: 24, created_at: Time.now.utc)
    make_post(user, media_id: media.id)
    stub_request(:post, "#{X}/media/upload").to_return(status: 200, body: JSON.generate(data: { id: "m-9" }),
                                                       headers: { "Content-Type" => "application/json" })
    stub_create_post
    P.run
    assert_requested(:post, "#{X}/tweets") { |r| JSON.parse(r.body).dig("media", "media_ids") == ["m-9"] }
  end

  def test_ambiguous_failure_retries_with_dedupe_check
    user = make_user
    post = make_post(user)
    stub_request(:post, "#{X}/tweets").to_return(status: 503, body: "{}")
    assert_equal 1, P.run[:retry]
    post.refresh
    assert_equal "scheduled", post.status
    assert post.needs_dedupe_check
    assert_in_delta Time.now.utc + 60, post.next_attempt_at, 5

    # X actually created it; the retry finds it instead of posting again.
    WebMock.reset!
    stub_timeline(["something else", "Hello world"])
    stub_create_post
    P.run(now: Time.now.utc + 61)
    post.refresh
    assert_equal "posted", post.status
    assert_equal "old-1", post.x_post_id
    assert_not_requested(:post, "#{X}/tweets")
  end

  def test_crashed_run_recovers_without_double_post
    user = make_user
    post = make_post(user, status: "publishing", attempts: 1)
    Cadence::Post.where(id: post.id).update(updated_at: Time.now.utc - 600)
    stub_timeline(["Hello world"])
    stub_create_post
    P.run
    assert_equal "posted", post.refresh.status
    assert_not_requested(:post, "#{X}/tweets")
  end

  def test_rate_limit_retries_at_reset_time
    post = make_post(make_user)
    reset = Time.now.utc.to_i + 900
    stub_request(:post, "#{X}/tweets").to_return(status: 429, headers: { "x-rate-limit-reset" => reset.to_s })
    P.run
    post.refresh
    assert_equal Time.at(reset).utc.to_i, post.next_attempt_at.to_i
    refute post.needs_dedupe_check
  end

  def test_gives_up_after_retries
    post = make_post(make_user, attempts: P::MAX_ATTEMPTS - 1)
    stub_request(:post, "#{X}/tweets").to_return(status: 500, body: "{}")
    P.run
    assert_equal "failed", post.refresh.status
    assert_equal "retries_exhausted", post.last_error
    assert_equal 1, Mail::TestMailer.deliveries.size
  end

  def test_duplicate_content_fails_permanently
    post = make_post(make_user)
    stub_create_post(status: 403, body: { detail: "You are not allowed to create a Tweet with duplicate content." })
    P.run
    post.refresh
    assert_equal "failed", post.status
    assert_equal "duplicate_content", post.last_error
    assert_match(/duplicate/, post.public_json[:error_message])
  end

  def test_out_of_credits_fails_with_clear_reason
    post = make_post(make_user)
    stub_create_post(status: 402, body: { title: "CreditsDepleted", detail: "credits depleted" })
    P.run
    post.refresh
    assert_equal "failed", post.status
    assert_equal "x_credits_depleted", post.last_error
    assert_match(/out of API credits/, post.public_json[:error_message])
  end

  def test_overdue_post_is_missed
    post = make_post(make_user, at: Time.now.utc - 13 * 3600)
    stub_create_post
    P.run
    assert_equal "missed", post.refresh.status
    assert_not_requested(:post, "#{X}/tweets")
    assert_match(/missed/, Mail::TestMailer.deliveries.last.subject)
  end

  def test_revoked_access_pauses_posts_and_needs_reconnect
    user = make_user
    first = make_post(user)
    later = make_post(user, at: Time.now.utc + 86_400, text: "tomorrow")
    stub_create_post(status: 401, body: { title: "Unauthorized" })
    stub_request(:post, "#{X}/oauth2/token").to_return(status: 400, body: JSON.generate(error: "invalid_grant"))
    P.run
    assert_equal "needs_reconnect", user.x_account.refresh.status
    assert_equal "account_needs_reconnect", first.refresh.last_error
    assert_equal "failed", later.refresh.status
  end

  def test_refreshes_expiring_token_and_stores_it_encrypted
    user = make_user
    user.x_account.update(token_expires_at: Time.now.utc + 30)
    make_post(user)
    stub_request(:post, "#{X}/oauth2/token")
      .to_return(status: 200, body: JSON.generate(access_token: "access-2", refresh_token: "refresh-2", expires_in: 7200))
    stub_create_post
    P.run
    acct = user.x_account.refresh
    assert_equal "access-2", acct.access_token
    refute_includes acct.access_token_enc, "access-2"
    assert_requested(:post, "#{X}/tweets") { |r| r.headers["Authorization"] == "Bearer access-2" }
  end
end

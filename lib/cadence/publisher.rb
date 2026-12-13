module Cadence
  # Publishes posts to X. Used by the per-minute worker (FR-24) and by "Post now".
  #
  # Never-twice guarantees (FR-25):
  # - A post is claimed with a conditional UPDATE (status scheduled -> publishing)
  #   before X is called, so overlapping runs can't both take it.
  # - If an attempt ends without a clear answer (timeout, 5xx, crash), the post
  #   is flagged needs_dedupe_check and the next attempt looks for identical
  #   text on the user's timeline before posting again.
  class Publisher
    BACKOFF = [60, 5 * 60, 15 * 60].freeze # seconds before retry 1, 2, 3
    MAX_ATTEMPTS = BACKOFF.size + 1
    STUCK_AFTER = 5 * 60
    BATCH = 50

    def self.run(now: Time.now.utc) = new.run(now: now)

    def run(now: Time.now.utc)
      recover_stuck(now)
      stats = Hash.new(0)
      due_ids(now).each do |id|
        post = Post[id]
        if overdue?(post, now)
          stats[:missed] += 1 if mark_missed(post, now)
          next
        end
        next unless claim(id, from: "scheduled", now: now)
        stats[publish(Post[id], now: now)] += 1
      end
      Alerts.check(now)
      Cadence.logger.info(event: "worker_run", **stats) if stats.any?
      stats
    end

    # Atomic: only one caller can move a post out of `from`.
    def claim(id, from:, now: Time.now.utc)
      Post.where(id: id, status: Array(from))
          .update(status: "publishing", attempts: Sequel[:attempts] + 1, updated_at: now) == 1
    end

    # Publishes a claimed post. Returns :posted, :retry, or :failed.
    # interactive: true is "Post now": no background retry, the user sees the result.
    def publish(post, now: Time.now.utc, interactive: false)
      account = post.user.x_account
      unless account&.connected?
        return fail!(post, account.nil? || account.status == "disconnected" ? "account_disconnected" : "account_needs_reconnect", now, notify: !interactive)
      end

      with_auth_retry(account) do |client|
        if post.needs_dedupe_check && (existing = find_existing(client, account, post))
          return posted!(post, existing, now, deduped: true)
        end
        media_ids = post.media ? [upload(client, post.media)] : []
        x_id = client.create_post(post.text, media_ids: media_ids)
        posted!(post, x_id, now)
      end
    rescue XClient::AuthError
      fail!(post, "account_needs_reconnect", now, notify: !interactive)
    rescue XClient::PermanentError => e
      fail!(post, e.code, now, status: e.status, notify: !interactive)
    rescue XClient::TransientError => e
      transient!(post, e, now, interactive: interactive)
    rescue Errno::ENOENT
      fail!(post, "media_missing", now, notify: !interactive)
    rescue StandardError => e
      # Unknown failure: we can't tell whether X acted, so check before retrying.
      Cadence.logger.error(event: "publish_crash", post_id: post.id, error: "#{e.class}: #{e.message}")
      transient!(post, XClient::TransientError.new(e.message, ambiguous: true), now, interactive: interactive)
    end

    private

    def due_ids(now)
      Post.where(status: "scheduled")
          .where { scheduled_at <= now }
          .where(Sequel.|({ next_attempt_at: nil }, Sequel[:next_attempt_at] <= now))
          .order(:scheduled_at).limit(BATCH).select_map(:id)
    end

    def overdue?(post, now)
      due_at = post.next_attempt_at || post.scheduled_at
      due_at && (now - due_at) > Config.missed_window_hours * 3600
    end

    def mark_missed(post, now)
      changed = Post.where(id: post.id, status: "scheduled")
                    .update(status: "missed", last_error: "missed", updated_at: now) == 1
      if changed
        log(post, "missed", nil, "overdue")
        Notifier.post_problem(post.refresh)
      end
      changed
    end

    # Posts left in `publishing` by a crashed run go back to the queue, flagged
    # so the next attempt checks X first.
    def recover_stuck(now)
      Post.where(status: "publishing").where { updated_at < now - STUCK_AFTER }.each do |p|
        Post.where(id: p.id, status: "publishing")
            .update(status: "scheduled", needs_dedupe_check: true, next_attempt_at: now, updated_at: now)
        Cadence.logger.warn(event: "publish_recovered", post_id: p.id, attempt: p.attempts)
      end
    end

    def with_auth_retry(account)
      yield XAuth.client_for(account)
    rescue XClient::AuthError
      # The access token may have been revoked early; one refresh, then give up.
      yield XAuth.client_for(account.refresh, force_refresh: true)
    end

    def upload(client, media)
      client.upload_media(media.data, media.mime_type)
    end

    def find_existing(client, account, post)
      normalized = post.text.strip
      client.recent_posts(account.x_user_id, max: 20).find { _1["text"].to_s.strip == normalized }&.fetch("id")
    end

    def posted!(post, x_id, now, deduped: false)
      post.update(status: "posted", x_post_id: x_id, posted_at: now, last_error: nil,
                  needs_dedupe_check: false, next_attempt_at: nil)
      log(post, deduped ? "posted_deduped" : "posted", 201, nil)
      :posted
    end

    def fail!(post, code, now, status: nil, notify: true)
      post.update(status: "failed", last_error: code, next_attempt_at: nil, updated_at: now)
      log(post, "failed", status, code)
      Notifier.post_problem(post) if notify
      :failed
    end

    def transient!(post, err, now, interactive:)
      dedupe = post.needs_dedupe_check || err.ambiguous
      if interactive || post.attempts >= MAX_ATTEMPTS
        post.update(needs_dedupe_check: dedupe)
        return fail!(post, interactive ? "retries_exhausted: #{err.message}" : "retries_exhausted", now,
                     status: err.status, notify: !interactive)
      end
      retry_at = err.retry_at || (now + BACKOFF[post.attempts - 1])
      post.update(status: "scheduled", next_attempt_at: retry_at, needs_dedupe_check: dedupe,
                  last_error: err.message, updated_at: now)
      log(post, "retry", err.status, err.message)
      :retry
    end

    def log(post, outcome, x_status, detail)
      PublishAttempt.create(post_id: post.id, user_id: post.user_id, attempt: post.attempts,
                            outcome: outcome, x_status: x_status, detail: detail, created_at: Time.now.utc)
      Cadence.logger.info(event: "publish_attempt", post_id: post.id, attempt: post.attempts,
                          outcome: outcome, x_status: x_status, detail: detail)
    end
  end

  # Alert when more than 5% of publish attempts in the last hour failed.
  module Alerts
    THRESHOLD = 0.05
    MIN_SAMPLE = 5

    class << self
      attr_accessor :last_alert_at

      def check(now)
        return if last_alert_at && now - last_alert_at < 3600
        recent = PublishAttempt.where { created_at > now - 3600 }
        total = recent.count
        return if total < MIN_SAMPLE
        failed = recent.where(outcome: %w[failed missed]).count
        rate = failed.to_f / total
        return if rate <= THRESHOLD
        self.last_alert_at = now
        Cadence.logger.error(event: "publish_failure_rate_alert", failed: failed, total: total, rate: rate.round(3))
        Notifier.ops_alert("Cadence publish failure rate #{(rate * 100).round(1)}%",
                           "#{failed} of #{total} publish attempts failed in the last hour.")
      end
    end
  end
end

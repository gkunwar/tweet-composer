require "mail"

module Cadence
  # Email notifications (FR-31). Without SMTP_HOST, emails are written to the log.
  module Notifier
    module_function

    def configure!
      Mail.defaults do
        if Config.test?
          delivery_method :test
        elsif !ENV["SMTP_HOST"].to_s.empty?
          delivery_method :smtp, address: ENV["SMTP_HOST"], port: Integer(ENV.fetch("SMTP_PORT", 587)),
                                 user_name: ENV["SMTP_USERNAME"], password: ENV["SMTP_PASSWORD"],
                                 authentication: :plain, enable_starttls_auto: true
        else
          delivery_method :logger, logger: Cadence.logger, severity: :info
        end
      end
    end

    def magic_link(email, url)
      deliver(email, "Your Cadence sign-in link",
              "Click to sign in to Cadence:\n\n#{url}\n\nThis link works once and expires in 15 minutes. " \
              "If you didn't ask for it, you can ignore this email.")
    end

    def post_problem(post)
      user = post.user
      return unless user.notify_failures
      verb = post.status == "missed" ? "was missed" : "failed to publish"
      deliver(user.email, "A scheduled post #{verb}",
              "Your post #{verb}.\n\n\"#{post.text}\"\n\n#{ErrorMessages.for(post.last_error)}\n\n" \
              "Retry or reschedule it here: #{Config.app_url}/queue?tab=failed")
    end

    def posts_paused(user, count, reason)
      return unless user.notify_failures
      deliver(user.email, "Your scheduled posts are paused",
              "#{count} scheduled post#{"s" unless count == 1} can't publish. #{ErrorMessages.for(reason)}\n\n" \
              "Reconnect: #{Config.app_url}/settings")
    end

    def digest(user, posts)
      lines = posts.map { |p| "- #{p.posted_at.utc.strftime("%b %-d %H:%M UTC")}: #{p.text.lines.first&.strip} #{p.x_url}" }
      deliver(user.email, "What you posted today (#{posts.size})", "Posted in the last 24 hours:\n\n#{lines.join("\n")}")
    end

    def ops_alert(subject, body)
      return if Config.alert_email.empty?
      deliver(Config.alert_email, subject, body)
    end

    def deliver(to, subject, body)
      from = Config.mail_from
      Mail.deliver do
        from from
        to to
        subject subject
        body body
      end
    rescue StandardError => e
      Cadence.logger.error(event: "email_failed", subject: subject, error: e.message)
    end
  end

  Notifier.configure!

  # Daily caps on AI calls (FR-17), over a rolling 24 hours.
  module RateLimiter
    class LimitReached < StandardError; end

    module_function

    def check!(user, kind)
      limit = kind == "draft" ? Config.daily_generation_limit : Config.daily_refine_limit
      used = Generation.where(user_id: user.id, kind: kind).where { created_at > Time.now.utc - 86_400 }.count
      return if used < limit
      what = kind == "draft" ? "draft generations" : "refines"
      raise LimitReached, "You've used all #{limit} #{what} for today. The limit resets over the next 24 hours."
    end

    def record(user, kind, input_chars:, had_image:, model:, latency_ms:)
      Generation.create(user_id: user.id, kind: kind, input_chars: input_chars, had_image: had_image,
                        model: model, latency_ms: latency_ms, created_at: Time.now.utc)
    end
  end

  # Turns schedule input into UTC (FR-22). Accepts an ISO time with offset, or a
  # wall-clock time ("2026-03-08T02:30") in the user's time zone.
  module Schedule
    module_function

    # Returns [utc_time, note]. `note` explains a DST adjustment, if any.
    def parse(user, scheduled_at: nil, local: nil, now: Time.now.utc)
      utc, note =
        if local && !local.to_s.empty?
          from_local(user.tz, local.to_s)
        elsif scheduled_at && !scheduled_at.to_s.empty?
          [Time.iso8601(scheduled_at.to_s).utc, nil]
        else
          raise ArgumentError, "Pick a date and time."
        end
      raise ArgumentError, "That time has already passed. Pick a time in the future." if utc < now - 30
      [utc, note]
    rescue Date::Error, ArgumentError => e
      raise ArgumentError, e.message.start_with?("Pick", "That") ? e.message : "That date and time isn't valid."
    end

    def from_local(tz, str)
      m = str.match(/\A(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})\z/) or raise ArgumentError, "That date and time isn't valid."
      y, mo, d, h, mi = m.captures.map(&:to_i)
      begin
        [tz.local_to_utc(Time.utc(y, mo, d, h, mi), dst: true).utc, nil]
      rescue TZInfo::PeriodNotFound
        # The clock skips this time (spring forward). Use the first valid time after it.
        resolved = tz.local_to_utc(Time.utc(y, mo, d, h, mi) + 3600, dst: true).utc
        [resolved, "That time doesn't exist in #{tz.identifier} because of daylight saving. " \
                   "Scheduled for #{format_local(tz, resolved)} instead."]
      end
    end

    def format_local(tz, utc) = tz.to_local(utc).strftime("%a %b %-d, %-l:%M %p")
  end
end

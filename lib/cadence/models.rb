require "tzinfo"

module Cadence
  Sequel::Model.db = Cadence.db
  Sequel::Model.plugin :timestamps, update_on_create: true
  Sequel::Model.plugin :json_serializer

  # UUID primary keys, generated in Ruby so SQLite and Postgres behave the same.
  module UuidKey
    def before_create
      self.id ||= SecureRandom.uuid
      super
    end
  end

  class User < Sequel::Model(:users)
    include UuidKey
    unrestrict_primary_key
    one_to_one :x_account, class: "Cadence::XAccount"
    one_to_many :posts, class: "Cadence::Post"
    one_to_many :media, class: "Cadence::Media"

    def tz
      TZInfo::Timezone.get(timezone)
    rescue TZInfo::InvalidTimezoneIdentifier
      TZInfo::Timezone.get("UTC")
    end
  end

  class LoginToken < Sequel::Model(:login_tokens); end

  class XAccount < Sequel::Model(:x_accounts)
    include UuidKey
    unrestrict_primary_key
    many_to_one :user, class: "Cadence::User"

    def access_token = Crypto.decrypt(access_token_enc)
    def refresh_token = Crypto.decrypt(refresh_token_enc)

    def access_token=(value)
      self.access_token_enc = Crypto.encrypt(value)
    end

    def refresh_token=(value)
      self.refresh_token_enc = Crypto.encrypt(value)
    end

    def connected? = status == "connected"

    def public_json
      { handle: handle, avatar_url: avatar_url, status: status }
    end
  end

  class Media < Sequel::Model(:media)
    include UuidKey
    unrestrict_primary_key
    many_to_one :user, class: "Cadence::User"

    def data = Storage.read(storage_path)
  end

  class Post < Sequel::Model(:posts)
    include UuidKey
    unrestrict_primary_key
    many_to_one :user, class: "Cadence::User"
    many_to_one :media, class: "Cadence::Media"

    STATUSES = %w[draft scheduled publishing posted failed missed cancelled].freeze

    def x_url
      return nil unless x_post_id
      handle = user.x_account&.handle || "i"
      "https://x.com/#{handle}/status/#{x_post_id}"
    end

    def public_json
      {
        id: id, text: text, mood: mood, angle: angle, status: status,
        media_id: media_id, media_url: media_id && "/media/#{media_id}",
        scheduled_at: scheduled_at&.utc&.iso8601, posted_at: posted_at&.utc&.iso8601,
        x_post_id: x_post_id, x_url: x_url, attempts: attempts, last_error: last_error,
        error_message: ErrorMessages.for(last_error)
      }
    end
  end

  class Generation < Sequel::Model(:generations); end
  class PublishAttempt < Sequel::Model(:publish_attempts); end

  # Turns stored error codes into copy that says what happened and how to fix it.
  module ErrorMessages
    MAP = {
      "duplicate_content" => "X rejected this as a duplicate of a recent post. Edit the text and try again.",
      "account_disconnected" => "Your X account was disconnected. Reconnect it in Settings, then retry.",
      "account_needs_reconnect" => "Cadence lost access to your X account. Reconnect it in Settings, then retry.",
      "missed" => "This post was too far overdue to publish safely. Reschedule it or post it now.",
      "retries_exhausted" => "X kept failing after several tries. Try again in a few minutes.",
      "x_credits_depleted" => "The X developer account behind Cadence is out of API credits. " \
                              "Add credits in the X developer portal, then retry.",
      "media_missing" => "The attached image is no longer available. Remove it or attach another one."
    }.freeze

    def self.for(code)
      return nil if code.nil?
      key = code.to_s.split(":", 2).first
      MAP[key] || code.to_s.sub(/\Acontent_rejected:\s*/, "X rejected this post: ")
    end
  end
end

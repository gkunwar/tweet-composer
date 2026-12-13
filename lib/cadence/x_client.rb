require "net/http"
require "uri"
require "json"
require "stringio"

module Cadence
  # Thin client for the X API v2. Endpoints per docs/prd.md section 10;
  # verify against developer.x.com before launch.
  class XClient
    AUTHORIZE_URL = "https://x.com/i/oauth2/authorize"
    API = "https://api.x.com/2"
    SCOPES = %w[tweet.read tweet.write users.read offline.access media.write].freeze

    class Error < StandardError
      attr_reader :status
      def initialize(msg, status: nil)
        super(msg)
        @status = status
      end
    end

    # 5xx, 429 and network errors. `ambiguous` means X may have acted anyway.
    class TransientError < Error
      attr_reader :retry_at, :ambiguous
      def initialize(msg, status: nil, retry_at: nil, ambiguous: false)
        super(msg, status: status)
        @retry_at = retry_at
        @ambiguous = ambiguous
      end
    end

    class AuthError < Error; end

    # Will never succeed as-is. `code` is a stable reason such as duplicate_content.
    class PermanentError < Error
      attr_reader :code
      def initialize(msg, code:, status: nil)
        super(msg, status: status)
        @code = code
      end
    end

    class << self
      def authorize_url(state:, code_challenge:)
        q = URI.encode_www_form(
          response_type: "code", client_id: Config.x_client_id, redirect_uri: Config.x_redirect_uri,
          scope: SCOPES.join(" "), state: state, code_challenge: code_challenge, code_challenge_method: "S256"
        )
        "#{AUTHORIZE_URL}?#{q}"
      end

      def exchange_code(code:, verifier:)
        token_request(grant_type: "authorization_code", code: code, redirect_uri: Config.x_redirect_uri,
                      code_verifier: verifier, client_id: Config.x_client_id)
      end

      def refresh(refresh_token)
        token_request(grant_type: "refresh_token", refresh_token: refresh_token, client_id: Config.x_client_id)
      end

      def revoke(token, hint: "access_token")
        form_post("#{API}/oauth2/revoke", token: token, token_type_hint: hint, client_id: Config.x_client_id)
      rescue Error, SystemCallError, Timeout::Error => e
        Cadence.logger.warn(event: "x_revoke_failed", error: e.message)
        nil
      end

      private

      def token_request(params)
        res = form_post("#{API}/oauth2/token", params)
        body = parse(res)
        raise AuthError.new("token request rejected: #{body["error"]}", status: res.code.to_i) if res.code.to_i == 400 || res.code.to_i == 401
        raise TransientError.new("token endpoint #{res.code}", status: res.code.to_i) unless res.is_a?(Net::HTTPSuccess)
        body
      end

      def form_post(url, params)
        uri = URI(url)
        req = Net::HTTP::Post.new(uri)
        req.set_form_data(params)
        # Confidential clients authenticate with HTTP Basic; public clients send client_id only.
        req.basic_auth(Config.x_client_id, Config.x_client_secret) unless Config.x_client_secret.empty?
        XClient.http(uri) { |h| h.request(req) }
      end
    end

    def self.http(uri, &)
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 5, read_timeout: 20, &)
    end

    def self.parse(res)
      res.body.to_s.empty? ? {} : JSON.parse(res.body)
    rescue JSON::ParserError
      {}
    end

    def initialize(access_token)
      @token = access_token
    end

    def me
      get("/users/me?user.fields=profile_image_url").fetch("data")
    end

    # Simple multipart upload for images. Returns the media id string.
    def upload_media(bytes, mime_type)
      uri = URI("#{API}/media/upload")
      req = Net::HTTP::Post.new(uri)
      req["Authorization"] = "Bearer #{@token}"
      io = StringIO.new(bytes)
      req.set_form([["media", io, { filename: "upload", content_type: mime_type }],
                    ["media_category", "tweet_image"]], "multipart/form-data")
      body = perform(uri, req, ambiguous: false)
      data = body["data"] || body
      (data["id"] || data["media_id_string"] || data["media_id"]).to_s
    end

    def create_post(text, media_ids: [])
      payload = { text: text }
      payload[:media] = { media_ids: media_ids } if media_ids.any?
      uri = URI("#{API}/tweets")
      req = Net::HTTP::Post.new(uri, "Content-Type" => "application/json")
      req["Authorization"] = "Bearer #{@token}"
      req.body = JSON.generate(payload)
      # A timeout or 5xx after sending may still have created the post.
      perform(uri, req, ambiguous: true).fetch("data").fetch("id")
    end

    # Most recent posts, newest first: [{ "id", "text" }]
    def recent_posts(x_user_id, max: 10)
      get("/users/#{x_user_id}/tweets?max_results=#{max.clamp(5, 100)}").fetch("data", [])
    end

    private

    def get(path)
      uri = URI("#{API}#{path}")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer #{@token}"
      perform(uri, req, ambiguous: false)
    end

    def perform(uri, req, ambiguous:)
      res = begin
        XClient.http(uri) { |h| h.request(req) }
      rescue Net::OpenTimeout, SocketError, Errno::ECONNREFUSED => e
        # Never reached X: safe to retry without a duplicate check.
        raise TransientError.new("network: #{e.class}", ambiguous: false)
      rescue Net::ReadTimeout, Timeout::Error, Errno::ECONNRESET, EOFError, OpenSSL::SSL::SSLError => e
        raise TransientError.new("network: #{e.class}", ambiguous: ambiguous)
      end
      classify!(res, ambiguous)
    end

    def classify!(res, ambiguous)
      status = res.code.to_i
      body = XClient.parse(res)
      return body if status.between?(200, 299)

      detail = body["detail"] || body["title"] || body.dig("errors", 0, "message") || res.message
      case status
      when 429
        reset = res["x-rate-limit-reset"].to_i
        raise TransientError.new("rate limited", status: 429, retry_at: reset.positive? ? Time.at(reset).utc : nil)
      when 500..599
        raise TransientError.new("X #{status}: #{detail}", status: status, ambiguous: ambiguous)
      when 401
        raise AuthError.new("unauthorized: #{detail}", status: 401)
      when 402
        # The developer account is out of API credits; nothing posts until it's topped up.
        raise PermanentError.new(detail.to_s, code: "x_credits_depleted", status: 402)
      else
        code = detail.to_s.match?(/duplicate/i) ? "duplicate_content" : "content_rejected: #{detail}"
        raise PermanentError.new(detail.to_s, code: code, status: status)
      end
    end
  end

  # Keeps an account's access token fresh and handles lost access (FR-3, FR-5).
  module XAuth
    REFRESH_MARGIN = 120

    module_function

    def client_for(account, force_refresh: false)
      raise XClient::AuthError, "account not connected" unless account&.connected?
      refresh!(account) if force_refresh || (account.token_expires_at && account.token_expires_at < Time.now.utc + REFRESH_MARGIN)
      XClient.new(account.access_token)
    end

    def refresh!(account)
      tokens = XClient.refresh(account.refresh_token)
      store_tokens(account, tokens)
    rescue XClient::AuthError
      mark_needs_reconnect!(account)
      raise
    end

    def store_tokens(account, tokens)
      account.access_token = tokens.fetch("access_token")
      account.refresh_token = tokens["refresh_token"] if tokens["refresh_token"]
      account.token_expires_at = Time.now.utc + tokens.fetch("expires_in", 7200).to_i
      account.status = "connected"
      account.save
    end

    def mark_needs_reconnect!(account)
      account.update(status: "needs_reconnect")
      Cadence.logger.warn(event: "x_needs_reconnect", user_id: account.user_id)
      pause_posts!(account.user, "account_needs_reconnect")
    end

    # Scheduled posts can't publish without access; fail them visibly and tell the user.
    def pause_posts!(user, reason)
      paused = Post.where(user_id: user.id, status: "scheduled").all
      return if paused.empty?
      Post.where(id: paused.map(&:id), status: "scheduled")
          .update(status: "failed", last_error: reason, updated_at: Time.now.utc)
      Notifier.posts_paused(user, paused.size, reason)
    end
  end
end

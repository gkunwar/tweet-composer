require_relative "config/boot"
require "sinatra/base"
require "rack/session"
require "erb"

module Cadence
  class App < Sinatra::Base
    MOODS = [
      ["Upbeat", "😊"], ["Hyped", "🚀"], ["Chill", "😌"], ["Reflective", "🤔"], ["Playful", "😜"],
      ["Witty", "😏"], ["Grateful", "🙏"], ["Frustrated", "😤"], ["Professional", "💼"]
    ].freeze
    MAX_CONTEXT = 4000
    MAX_VOICE = 1000
    SAFE_METHODS = %w[GET HEAD OPTIONS].freeze

    configure do
      set :root, __dir__
      set :views, File.join(__dir__, "views")
      set :public_folder, File.join(__dir__, "public")
      set :show_exceptions, false
      set :raise_errors, Config.test?
      set :host_authorization, { permitted_hosts: [] } # APP_URL decides the host
      use Rack::Session::Cookie,
          key: "cadence.session", secret: Config.session_secret, same_site: :lax,
          secure: Config.force_ssl?, httponly: true, expire_after: 60 * 60 * 24 * 30
    end

    # ---------- filters ----------

    before do
      if Config.force_ssl? && request.scheme != "https" && request.env["HTTP_X_FORWARDED_PROTO"] != "https"
        redirect "https://#{request.host}#{request.fullpath}", 301
      end
      headers "Strict-Transport-Security" => "max-age=31536000; includeSubDomains" if Config.force_ssl?
      headers "X-Content-Type-Options" => "nosniff", "Referrer-Policy" => "strict-origin-when-cross-origin",
              "X-Frame-Options" => "DENY"
      session[:csrf] ||= SecureRandom.hex(32)
      verify_csrf! unless SAFE_METHODS.include?(request.request_method) || request.path_info == "/api/cron/publish"
    end

    # ---------- helpers ----------

    helpers do
      def current_user
        return @current_user if defined?(@current_user)
        @current_user = session[:user_id] && User[session[:user_id]]
      end

      def require_user!
        return current_user if current_user
        api? ? halt_json(401, "Sign in to continue.") : redirect("/login")
      end

      def api? = request.path_info.start_with?("/api/")

      def csrf_token = session[:csrf]

      def verify_csrf!
        sent = request.env["HTTP_X_CSRF_TOKEN"] || params["csrf"]
        return if sent && Rack::Utils.secure_compare(sent.to_s, session[:csrf].to_s)
        halt_json(403, "Your session expired. Reload the page and try again.")
      end

      def json(obj, status = 200)
        content_type :json
        halt status, JSON.generate(obj)
      end

      def halt_json(status, message, extra = {})
        content_type :json
        halt status, JSON.generate({ error: message }.merge(extra))
      end

      def body_params
        @body_params ||= if request.media_type == "application/json"
          request.body.rewind
          JSON.parse(request.body.read.then { _1.empty? ? "{}" : _1 })
        else
          params
        end
      rescue JSON::ParserError
        halt_json(400, "Malformed request.")
      end

      def h(text) = Rack::Utils.escape_html(text.to_s)

      def own_post!(id)
        Post.where(id: id.to_s, user_id: current_user.id).first || halt_json(404, "Post not found.")
      end

      def own_media(id)
        return nil if id.nil? || id.to_s.empty?
        Media.where(id: id.to_s, user_id: current_user.id).first || halt_json(422, "That image is no longer available.")
      end

      def x_account = current_user&.x_account

      # nil for a blank link; halts with a readable message for a bad or private one.
      def fetch_link(url)
        return nil if url.to_s.strip.empty?
        LinkPreview.fetch_or_bare(url)
      rescue LinkPreview::Error => e
        halt_json(422, e.message)
      end

      def require_x!
        acct = x_account
        return acct if acct&.connected?
        halt_json(409, acct ? "Cadence lost access to your X account. Reconnect it in Settings." : "Connect your X account first.",
                  code: "x_not_connected")
      end

      def local_time(utc) = utc && Schedule.format_local(current_user.tz, utc)

      def sign_in(user)
        session.delete(:user_id)
        session[:user_id] = user.id
        session[:csrf] = SecureRandom.hex(32)
        redirect(user.onboarded ? "/compose" : "/onboarding")
      end

      def find_or_create_user(email:, name: nil, google_sub: nil)
        email = email.to_s.strip.downcase
        user = (google_sub && User.first(google_sub: google_sub)) || User.first(email: email)
        if user
          user.update(google_sub: google_sub) if google_sub && user.google_sub.nil?
          return user
        end
        tz = session[:tz_hint].to_s
        tz = "UTC" unless TZInfo::Timezone.all_identifiers.include?(tz)
        User.create(email: email, name: name, google_sub: google_sub, timezone: tz, created_at: Time.now.utc)
      end

      def pkce_pair
        verifier = SecureRandom.urlsafe_base64(64)
        challenge = Base64.urlsafe_encode64(OpenSSL::Digest::SHA256.digest(verifier), padding: false)
        [verifier, challenge]
      end
    end

    error do
      e = env["sinatra.error"]
      Cadence.logger.error(event: "unhandled", path: request.path_info, error: "#{e.class}: #{e.message}")
      api? ? halt_json(500, "Something went wrong on our side. Try again.") : erb(:error, locals: { message: "Something went wrong on our side." })
    end

    not_found do
      api? ? halt_json(404, "Not found.") : erb(:error, locals: { message: "That page doesn't exist." })
    end

    # ---------- pages ----------

    get "/" do
      redirect(current_user ? "/compose" : "/login")
    end

    get "/login" do
      redirect "/compose" if current_user
      erb :login, locals: { sent_to: nil, dev_link: nil, error: nil }
    end

    get "/onboarding" do
      require_user!
      erb :onboarding
    end

    post "/onboarding" do
      require_user!
      voice = params["voice_profile"].to_s.strip[0, MAX_VOICE]
      current_user.update(voice_profile: voice.empty? ? current_user.voice_profile : voice, onboarded: true)
      redirect "/compose"
    end

    get "/compose" do
      require_user!
      erb :compose
    end

    get "/queue" do
      require_user!
      erb :queue
    end

    get "/settings" do
      require_user!
      erb :settings, locals: { saved: params["saved"] }
    end

    post "/settings" do
      require_user!
      tz = params["timezone"].to_s
      attrs = {
        voice_profile: params["voice_profile"].to_s.strip[0, MAX_VOICE],
        notify_failures: params["notify_failures"] == "1",
        notify_digest: params["notify_digest"] == "1"
      }
      attrs[:timezone] = tz if TZInfo::Timezone.all_identifiers.include?(tz)
      current_user.update(attrs)
      redirect "/settings?saved=1"
    end

    post "/account/delete" do
      user = require_user!
      halt_json(422, "Type DELETE to confirm.") unless params["confirm"] == "DELETE"
      if (acct = user.x_account)
        XClient.revoke(acct.refresh_token, hint: "refresh_token") if acct.refresh_token
        XClient.revoke(acct.access_token)
      end
      user.media.each { Storage.delete(_1.storage_path) }
      Cadence.db.transaction do
        PublishAttempt.where(user_id: user.id).delete
        user.destroy
      end
      session.clear
      redirect "/login?deleted=1"
    end

    get "/media/:id" do
      require_user!
      m = Media.where(id: params[:id], user_id: current_user.id).first or halt 404
      content_type m.mime_type
      cache_control :private, max_age: 3600
      Storage.read(m.storage_path)
    end

    # ---------- sign in ----------

    post "/auth/magic" do
      session[:tz_hint] = params["tz"].to_s[0, 64]
      email = params["email"].to_s.strip.downcase
      unless email.match?(/\A[^@\s]+@[^@\s]+\.[^@\s]+\z/) && email.size <= 254
        halt erb(:login, locals: { sent_to: nil, dev_link: nil, error: "Enter a valid email address." })
      end
      token = SecureRandom.urlsafe_base64(32)
      LoginToken.create(email: email, token_digest: Crypto.digest(token), expires_at: Time.now.utc + 900, created_at: Time.now.utc)
      link = "#{Config.app_url}/auth/magic/#{token}"
      Notifier.magic_link(email, link)
      erb :login, locals: { sent_to: email, dev_link: Config.production? ? nil : link, error: nil }
    end

    get "/auth/magic/:token" do
      digest = Crypto.digest(params[:token].to_s)
      claimed = LoginToken.where(token_digest: digest, used_at: nil).where { expires_at > Time.now.utc }
                          .update(used_at: Time.now.utc)
      if claimed != 1
        halt erb(:login, locals: { sent_to: nil, dev_link: nil, error: "That sign-in link has expired or was already used. Request a new one." })
      end
      sign_in(find_or_create_user(email: LoginToken.first(token_digest: digest).email))
    end

    get "/auth/google" do
      halt 404 unless Config.google_enabled?
      session[:tz_hint] = params["tz"].to_s[0, 64] if params["tz"]
      session[:google_state] = SecureRandom.hex(16)
      q = URI.encode_www_form(client_id: Config.google_client_id, redirect_uri: "#{Config.app_url}/auth/google/callback",
                              response_type: "code", scope: "openid email profile", state: session[:google_state])
      redirect "https://accounts.google.com/o/oauth2/v2/auth?#{q}"
    end

    get "/auth/google/callback" do
      halt 404 unless Config.google_enabled?
      expected = session.delete(:google_state)
      unless expected && params["state"] && Rack::Utils.secure_compare(expected, params["state"].to_s) && params["code"]
        halt erb(:login, locals: { sent_to: nil, dev_link: nil, error: "Google sign-in was cancelled. Try again." })
      end
      token_res = Net::HTTP.post_form(URI("https://oauth2.googleapis.com/token"),
                                      code: params["code"], client_id: Config.google_client_id,
                                      client_secret: Config.google_client_secret,
                                      redirect_uri: "#{Config.app_url}/auth/google/callback", grant_type: "authorization_code")
      access = JSON.parse(token_res.body)["access_token"]
      uri = URI("https://openidconnect.googleapis.com/v1/userinfo")
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer #{access}"
      info = JSON.parse(Net::HTTP.start(uri.host, uri.port, use_ssl: true) { _1.request(req) }.body)
      unless info["email"] && info["email_verified"]
        halt erb(:login, locals: { sent_to: nil, dev_link: nil, error: "Google didn't share a verified email address." })
      end
      sign_in(find_or_create_user(email: info["email"], name: info["name"], google_sub: info["sub"]))
    end

    post "/logout" do
      session.clear
      redirect "/login"
    end

    # ---------- X connection ----------

    get "/api/x/connect" do
      require_user!
      if Config.x_client_id.empty?
        halt erb(:error, locals: { message: "X isn't configured on this server. Set X_CLIENT_ID and X_CLIENT_SECRET." })
      end
      verifier, challenge = pkce_pair
      session[:x_oauth] = { "state" => SecureRandom.hex(16), "verifier" => verifier, "return_to" => params["return_to"] }
      redirect XClient.authorize_url(state: session[:x_oauth]["state"], code_challenge: challenge)
    end

    get "/api/x/callback" do
      user = require_user!
      oauth = session.delete(:x_oauth) || {}
      return_to = %w[/onboarding /settings].include?(oauth["return_to"]) ? oauth["return_to"] : "/settings"
      unless oauth["state"] && params["state"] && Rack::Utils.secure_compare(oauth["state"], params["state"].to_s) && params["code"]
        redirect "#{return_to}?x=cancelled"
      end
      tokens = XClient.exchange_code(code: params["code"], verifier: oauth["verifier"])
      me = XClient.new(tokens.fetch("access_token")).me
      acct = user.x_account || XAccount.new(user_id: user.id, created_at: Time.now.utc)
      acct.set(x_user_id: me["id"], handle: me["username"], avatar_url: me["profile_image_url"])
      XAuth.store_tokens(acct, tokens)
      redirect "#{return_to}?x=connected"
    rescue XClient::Error => e
      Cadence.logger.warn(event: "x_connect_failed", error: e.message)
      redirect "#{return_to || "/settings"}?x=failed"
    end

    post "/api/x/disconnect" do
      user = require_user!
      if (acct = user.x_account)
        XClient.revoke(acct.refresh_token, hint: "refresh_token") if acct.refresh_token
        XClient.revoke(acct.access_token)
        acct.destroy
        XAuth.pause_posts!(user, "account_disconnected")
      end
      json(ok: true)
    end

    # ---------- media ----------

    post "/api/media" do
      user = require_user!
      file = params["image"]
      halt_json(422, "Choose an image to upload.") unless file.is_a?(Hash) && file[:tempfile]
      size = file[:tempfile].size
      halt_json(422, "That image is #{(size / 1_048_576.0).round(1)} MB. Images must be 5 MB or smaller.") if size > ImageInfo::MAX_BYTES
      bytes = file[:tempfile].read
      mime, width, height = ImageInfo.inspect_bytes(bytes)
      halt_json(422, "That file type isn't supported. Use a JPEG, PNG, WebP, or GIF.") unless mime
      id = SecureRandom.uuid
      path = Storage.write("#{user.id}/#{id}.#{ImageInfo::TYPES[mime]}", bytes)
      Media.create(id: id, user_id: user.id, storage_path: path, mime_type: mime, size_bytes: bytes.bytesize,
                   width: width, height: height, created_at: Time.now.utc)
      json({ media_id: id, url: "/media/#{id}", mime_type: mime, width: width, height: height }, 201)
    end

    # ---------- drafts ----------

    post "/api/drafts/generate" do
      user = require_user!
      p = body_params
      context = p["context"].to_s.strip
      link = fetch_link(p["link_url"])
      halt_json(422, "Tell Cadence what's going on, or add a link.") if context.empty? && link.nil?
      halt_json(422, "Keep the context under #{MAX_CONTEXT} characters.") if context.length > MAX_CONTEXT
      mood = p["mood"].to_s.strip[0, 120]
      mood = "Upbeat" if mood.empty?
      media = own_media(p["media_id"])
      begin
        RateLimiter.check!(user, "draft")
      rescue RateLimiter::LimitReached => e
        halt_json(429, e.message, code: "limit_reached")
      end

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      begin
        drafts = DraftWriter.new.generate(
          context: context, mood: mood, voice_profile: user.voice_profile,
          image: media && { data: media.data, mime_type: media.mime_type }, link: link,
          length: p["length"].to_s, hashtags: p["hashtags"].to_s, emoji: p["emoji"] != false && p["emoji"] != "false"
        )
      rescue DraftWriter::Error => e
        halt_json(502, e.message)
      ensure
        RateLimiter.record(user, "draft", input_chars: context.length, had_image: !media.nil?, model: Config.draft_model,
                           latency_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round)
      end
      json(drafts: drafts.map { _1.merge(length: TweetLength.weighted(_1[:text])) })
    end

    post "/api/links/preview" do
      require_user!
      link = fetch_link(body_params["url"]) || halt_json(422, "Paste a link first.")
      json(link: link)
    end

    post "/api/drafts/refine" do
      user = require_user!
      p = body_params
      text = p["text"].to_s.strip
      halt_json(422, "There's nothing to refine yet.") if text.empty?
      halt_json(422, "Unknown refine option.") unless DraftWriter::REFINES.key?(p["instruction"])
      begin
        RateLimiter.check!(user, "refine")
      rescue RateLimiter::LimitReached => e
        halt_json(429, e.message, code: "limit_reached")
      end
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      begin
        out = DraftWriter.new.refine(text: text[0, 2000], instruction: p["instruction"], mood: p["mood"].to_s[0, 120],
                                     voice_profile: user.voice_profile)
      rescue DraftWriter::Error => e
        halt_json(502, e.message)
      ensure
        RateLimiter.record(user, "refine", input_chars: text.length, had_image: false, model: Config.refine_model,
                           latency_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round)
      end
      json(text: out, length: TweetLength.weighted(out))
    end

    # ---------- posts ----------

    get "/api/posts" do
      user = require_user!
      statuses = case params["status"]
                 when "scheduled" then %w[scheduled publishing]
                 when "posted" then %w[posted]
                 when "failed" then %w[failed missed]
                 when nil, "" then Post::STATUSES
                 else params["status"].to_s.split(",") & Post::STATUSES
                 end
      ds = Post.where(user_id: user.id, status: statuses).eager(:media)
      ds = params["status"] == "scheduled" ? ds.order(:scheduled_at) : ds.order(Sequel.desc(Sequel.function(:coalesce, :posted_at, :updated_at)))
      json(posts: ds.limit(200).all.map(&:public_json))
    end

    get "/api/time/resolve" do
      require_user!
      utc, note = Schedule.parse(current_user, local: params["local"], scheduled_at: params["scheduled_at"])
      json(scheduled_at: utc.iso8601, local: local_time(utc), note: note)
    rescue ArgumentError => e
      halt_json(422, e.message)
    end

    post "/api/posts" do
      user = require_user!
      p = body_params
      text = p["text"].to_s.strip
      halt_json(422, "Write something to post.") if text.empty?
      halt_json(422, "This post is over 280 characters. Shorten it to post or schedule.") unless TweetLength.valid?(text)
      media = own_media(p["media_id"])
      require_x!
      now = Time.now.utc
      base = { user_id: user.id, text: text, mood: p["mood"].to_s[0, 120], angle: p["angle"].to_s[0, 60],
               media_id: media&.id, created_at: now }

      case p["mode"]
      when "now"
        post = Post.create(base.merge(status: "publishing", attempts: 1))
        result = Publisher.new.publish(post, now: now, interactive: true)
        post.refresh
        if result == :posted
          json({ post: post.public_json, message: "Posted" }, 201)
        else
          json({ post: post.public_json, error: post.public_json[:error_message] }, 502)
        end
      when "schedule"
        begin
          at, note = Schedule.parse(user, scheduled_at: p["scheduled_at"], local: p["scheduled_local"], now: now)
        rescue ArgumentError => e
          halt_json(422, e.message)
        end
        post = Post.create(base.merge(status: "scheduled", scheduled_at: at))
        json({ post: post.public_json, message: "Scheduled for #{local_time(at)}", note: note }, 201)
      else
        halt_json(422, "Choose Post now or Schedule.")
      end
    end

    patch "/api/posts/:id" do
      user = require_user!
      post = own_post!(params[:id])
      p = body_params
      changes = { updated_at: Time.now.utc }
      if p.key?("text")
        text = p["text"].to_s.strip
        halt_json(422, "This post is over 280 characters. Shorten it to save.") unless TweetLength.valid?(text)
        changes[:text] = text
        changes[:needs_dedupe_check] = false
      end
      changes[:media_id] = own_media(p["media_id"])&.id if p.key?("media_id")
      note = nil
      if p.key?("scheduled_at") || p.key?("scheduled_local")
        begin
          changes[:scheduled_at], note = Schedule.parse(user, scheduled_at: p["scheduled_at"], local: p["scheduled_local"])
        rescue ArgumentError => e
          halt_json(422, e.message)
        end
        changes.merge!(next_attempt_at: nil)
      end

      # Rescheduling a failed or missed post puts it back in the queue.
      from = %w[scheduled]
      if changes[:scheduled_at] && %w[failed missed].include?(post.status)
        require_x!
        from = %w[failed missed]
        changes.merge!(status: "scheduled", attempts: 0, last_error: nil)
      end

      updated = Post.where(id: post.id, status: from).update(changes)
      if updated != 1
        msg = post.refresh.status == "publishing" ? "This post is already publishing." : "This post can no longer be edited."
        halt_json(409, msg)
      end
      post.refresh
      json(post: post.public_json, message: changes[:scheduled_at] ? "Scheduled for #{local_time(post.scheduled_at)}" : "Saved", note: note)
    end

    post "/api/posts/:id/publish-now" do
      require_user!
      post = own_post!(params[:id])
      require_x!
      publisher = Publisher.new
      unless publisher.claim(post.id, from: %w[scheduled failed missed])
        halt_json(409, post.refresh.status == "publishing" ? "This post is already publishing." : "This post can't be published now.")
      end
      result = publisher.publish(post.refresh, interactive: true)
      post.refresh
      if result == :posted
        json(post: post.public_json, message: "Posted")
      else
        json({ post: post.public_json, error: post.public_json[:error_message] }, 502)
      end
    end

    delete "/api/posts/:id" do
      require_user!
      post = own_post!(params[:id])
      updated = Post.where(id: post.id, status: %w[scheduled failed missed draft])
                    .update(status: "cancelled", updated_at: Time.now.utc)
      if updated != 1
        halt_json(409, post.refresh.status == "publishing" ? "This post is already publishing." : "This post can't be cancelled.")
      end
      json(post: post.refresh.public_json, message: "Cancelled")
    end

    # ---------- worker entry point ----------

    post "/api/cron/publish" do
      secret = Config.cron_secret
      sent = request.env["HTTP_AUTHORIZATION"].to_s.delete_prefix("Bearer ")
      halt_json(401, "unauthorized") if secret.empty? || !Rack::Utils.secure_compare(sent, secret)
      json(Publisher.run.transform_keys(&:to_s))
    end
  end
end

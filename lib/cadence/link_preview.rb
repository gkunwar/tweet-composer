require "net/http"
require "uri"
require "ipaddr"
require "resolv"
require "cgi"

module Cadence
  # Fetches a page's title and description so drafts can be written about a link.
  #
  # The server runs on a private network, so fetching user-supplied URLs must not
  # reach internal hosts: every hop's address is resolved, checked against
  # private ranges, and the connection is pinned to the checked IP.
  module LinkPreview
    class Error < StandardError; end
    # The link is fine but the page couldn't be read (blocked bots, timeout, 4xx/5xx).
    class Unreachable < Error; end

    MAX_BYTES = 512 * 1024
    MAX_REDIRECTS = 3
    TTL = 600

    BLOCKED = %w[
      0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12
      192.0.0.0/24 192.168.0.0/16 198.18.0.0/15 224.0.0.0/4 240.0.0.0/4
      ::/128 ::1/128 fc00::/7 fe80::/10 ff00::/8
    ].map { IPAddr.new(_1) }.freeze

    @cache = {}
    @mutex = Mutex.new

    class << self
      # Hostname -> list of IP strings. Replaceable in tests.
      attr_writer :resolver

      def resolver
        @resolver ||= ->(host) { Resolv.getaddresses(host) }
      end

      # Returns { url:, title:, description:, site_name: }.
      def fetch(url)
        uri = normalize(url)
        cached = @mutex.synchronize { @cache[uri.to_s] }
        return cached[:data] if cached && Time.now - cached[:at] < TTL

        # Post the link as entered (normalized), not wherever it redirected.
        data = fetch_uncached(uri).merge(url: uri.to_s)
        @mutex.synchronize do
          @cache.shift while @cache.size >= 500
          @cache[uri.to_s] = { data: data, at: Time.now }
        end
        data
      end

      def clear_cache! = @mutex.synchronize { @cache.clear }

      # Like fetch, but an unreadable page still yields a URL-only preview.
      def fetch_or_bare(url)
        fetch(url)
      rescue Unreachable
        uri = normalize(url)
        { url: uri.to_s, title: nil, description: nil, site_name: uri.host.delete_prefix("www."), unreadable: true }
      end

      def normalize(url)
        url = url.to_s.strip
        url = "https://#{url}" unless url.match?(%r{\A[a-z][a-z0-9+.-]*://}i)
        uri = URI.parse(url)
        raise Error, "Links must start with http:// or https://." unless %w[http https].include?(uri.scheme&.downcase)
        raise Error, "That link doesn't look right." if uri.host.to_s.empty? || uri.userinfo
        raise Error, "That link is too long." if url.length > 2000
        uri
      rescue URI::InvalidURIError
        raise Error, "That link doesn't look right."
      end

      private

      def fetch_uncached(uri)
        MAX_REDIRECTS.succ.times do
          res, body = request(uri)
          if res.is_a?(Net::HTTPRedirection) && res["location"]
            uri = normalize(URI.join(uri.to_s, res["location"]).to_s)
            next
          end
          raise Unreachable, "That page couldn't be loaded (#{res.code})." unless res.is_a?(Net::HTTPSuccess)
          return parse(uri, body, res["content-type"].to_s)
        end
        raise Error, "That link redirects too many times."
      end

      # Returns [response, body], reading at most MAX_BYTES of the body.
      def request(uri)
        ip = safe_ip(uri.host)
        http = Net::HTTP.new(uri.host, uri.port)
        http.ipaddr = ip # connect to the address we checked, not a fresh lookup
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = 4
        http.read_timeout = 6
        req = Net::HTTP::Get.new(uri.request_uri.empty? ? "/" : uri.request_uri)
        req["User-Agent"] = "CadenceBot/1.0 (link preview)"
        req["Accept"] = "text/html,application/xhtml+xml"
        body = +""
        res = http.start do |h|
          h.request(req) do |r|
            next unless r.is_a?(Net::HTTPSuccess)
            r.read_body do |chunk|
              body << chunk
              break if body.bytesize >= MAX_BYTES
            end
          end
        end
        [res, body]
      rescue Error
        raise
      rescue StandardError => e
        Cadence.logger.info(event: "link_preview_failed", host: uri.host, error: e.class.name)
        raise Unreachable, "That page couldn't be loaded."
      end

      def safe_ip(host)
        bare = host.delete_prefix("[").delete_suffix("]")
        ips = ip_literal?(bare) ? [bare] : Array(resolver.call(host))
        raise Error, "That site couldn't be found." if ips.empty?
        raise Error, "Links to private or local network addresses aren't allowed." if ips.any? { blocked?(_1) }
        ips.first
      end

      def ip_literal?(str)
        IPAddr.new(str)
        true
      rescue IPAddr::InvalidAddressError
        false
      end

      def blocked?(ip)
        addr = IPAddr.new(ip)
        addr = addr.native if addr.ipv4_mapped?
        BLOCKED.any? { _1.family == addr.family && _1.include?(addr) }
      rescue IPAddr::InvalidAddressError
        true
      end

      def parse(uri, html, content_type)
        page = { url: uri.to_s, title: nil, description: nil, site_name: uri.host.delete_prefix("www.") }
        return page unless content_type.empty? || content_type.include?("html")

        html = html.dup.force_encoding(Encoding::UTF_8).scrub("")
        metas = html.scan(/<meta\s[^>]*>/i).filter_map do |tag|
          key = tag[/\s(?:property|name)\s*=\s*["']([^"']+)["']/i, 1]&.downcase
          value = tag[/\scontent\s*=\s*"([^"]*)"/i, 1] || tag[/\scontent\s*=\s*'([^']*)'/i, 1]
          [key, value] if key && value
        end.to_h

        title = metas["og:title"] || metas["twitter:title"] || html[%r{<title[^>]*>(.*?)</title>}im, 1]
        description = metas["og:description"] || metas["twitter:description"] || metas["description"]
        page[:title] = clean(title, 200)
        page[:description] = clean(description, 500)
        page[:site_name] = clean(metas["og:site_name"], 80) || page[:site_name]
        page
      end

      def clean(text, max)
        return nil if text.nil?
        out = CGI.unescapeHTML(text.gsub(/<[^>]+>/, " ")).gsub(/\s+/, " ").strip
        out.empty? ? nil : out[0, max]
      end
    end
  end
end

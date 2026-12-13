module Cadence
  # Server-side port of twitter-text's v3 weighted length config.
  # The browser uses the official twitter-text JS library; this mirrors it so
  # the server can enforce the 280 limit. (The twitter-text gem needs libidn
  # system headers, so it isn't a dependency.)
  module TweetLength
    MAX = 280
    SCALE = 100
    DEFAULT_WEIGHT = 200
    URL_LENGTH = 23
    LIGHT_RANGES = [0..4351, 8192..8205, 8208..8223, 8242..8247].freeze

    TLDS = %w[com net org io co ai app dev me info biz us uk ca de fr jp in au xyz gg tv ly so to sh].freeze
    URL_RE = %r{
      (?:https?://[^\s]+)
      |
      (?<![@\w.-])(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+(?:#{TLDS.join("|")})\b(?:/[^\s]*)?
    }xi
    EMOJI_RE = /\p{Extended_Pictographic}|\p{Regional_Indicator}/

    module_function

    def weighted(text)
      text = text.to_s.unicode_normalize(:nfc)
      units = 0
      # Each URL counts as 23; trailing punctuation isn't part of the URL.
      rest = text.gsub(URL_RE) do |url|
        units += URL_LENGTH * SCALE
        url[/[.,!?;:)]+\z/].to_s
      end
      rest.each_grapheme_cluster do |g|
        if g.match?(EMOJI_RE)
          units += DEFAULT_WEIGHT
        else
          g.each_codepoint { |cp| units += LIGHT_RANGES.any? { |r| r.cover?(cp) } ? SCALE : DEFAULT_WEIGHT }
        end
      end
      units / SCALE
    end

    def valid?(text) = !text.to_s.strip.empty? && weighted(text) <= MAX
  end
end

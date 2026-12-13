require "anthropic"
require "base64"

module Cadence
  # Writes and refines drafts with Claude. Server-side only (FR-12).
  class DraftWriter
    class Error < StandardError; end

    FAIL_MESSAGE = "Couldn't write drafts, try again or rephrase."

    LENGTHS = {
      "short" => "under 120 characters",
      "medium" => "under 200 characters",
      "long" => "up to 280 characters"
    }.freeze

    REFINES = {
      "shorter" => "Make it noticeably shorter while keeping the key point.",
      "punchier" => "Make it punchier: stronger verbs, tighter rhythm, a sharper opening.",
      "funnier" => "Make it funnier, in a way that fits the mood. Keep it natural, not forced.",
      "question" => "Add a short question that invites replies, keeping it within the limit."
    }.freeze

    DRAFTS_SCHEMA = {
      type: "object",
      properties: {
        drafts: {
          type: "array",
          items: {
            type: "object",
            properties: { angle: { type: "string" }, text: { type: "string" } },
            required: %w[angle text],
            additionalProperties: false
          }
        }
      },
      required: ["drafts"],
      additionalProperties: false
    }.freeze

    TEXT_SCHEMA = {
      type: "object",
      properties: { text: { type: "string" } },
      required: ["text"],
      additionalProperties: false
    }.freeze

    SYSTEM = <<~PROMPT.freeze
      You write posts for X (Twitter) on behalf of one person, in their own first-person voice.
      They tell you what's going on and how they feel; you turn it into posts they would be happy to publish as their own.

      Rules:
      - Write as the person ("I", "we"), never about them, and never like a brand or a marketing bot.
      - Only use facts, numbers, names, and links that appear in their context. If something isn't there, leave it out rather than inventing it.
      - Every post must be at most 280 characters as X counts them (links count as 23, emoji count as 2). Aim inside the requested length.
      - Follow the hashtag and emoji settings exactly.
      - If an image is attached, refer to what it shows naturally, the way a person would when sharing it. Don't write a caption or describe it literally.
      - Match the mood in word choice and rhythm, without naming the mood.
    PROMPT

    class << self
      attr_writer :client

      def client
        @client ||= Anthropic::Client.new(max_retries: 1, timeout: 45)
      end
    end

    # Returns [{ angle:, text:, too_long: }]
    def generate(context:, mood:, voice_profile: nil, image: nil, length: "medium", hashtags: "none", emoji: true)
      prompt = <<~TEXT
        #{voice_block(voice_profile)}What's going on:
        <context>
        #{context}
        </context>

        Mood: #{mood}
        Length: #{LENGTHS.fetch(length, LENGTHS["medium"])}
        Hashtags: #{hashtags == "some" ? "include 1–2 relevant hashtags" : "no hashtags"}
        Emoji: #{emoji ? "a few are fine where they fit" : "no emoji"}

        Write 3 distinct drafts, each from a different angle (for example: the story, the takeaway, the hot take).
        Give each a 1–3 word angle label.
      TEXT

      content = []
      if image
        content << { type: "image", source: { type: "base64", media_type: image[:mime_type], data: Base64.strict_encode64(image[:data]) } }
      end
      content << { type: "text", text: prompt }

      data = call(model: Config.draft_model, max_tokens: 4000, content: content, schema: DRAFTS_SCHEMA, effort: :low)
      drafts = Array(data["drafts"]).filter_map do |d|
        text = d["text"].to_s.strip
        next if text.empty?
        { angle: d["angle"].to_s.strip.then { _1.empty? ? "Draft" : _1 }, text: text }
      end.first(3)
      raise Error, FAIL_MESSAGE if drafts.empty?

      drafts.map do |d|
        next d.merge(too_long: false) if TweetLength.valid?(d[:text])
        shorter = begin
          refine(text: d[:text], instruction: "shorter", mood: mood)
        rescue Error
          d[:text]
        end
        { angle: d[:angle], text: shorter, too_long: !TweetLength.valid?(shorter) }
      end
    end

    def refine(text:, instruction:, mood: nil, voice_profile: nil)
      how = REFINES.fetch(instruction) { raise ArgumentError, "unknown refine instruction" }
      prompt = <<~TEXT
        #{voice_block(voice_profile)}Rewrite this post. #{how}
        Keep every fact and the #{mood.to_s.empty? ? "original" : mood} mood. Don't add facts, numbers, or names.
        It must be at most 280 characters as X counts them.

        <post>
        #{text}
        </post>
      TEXT
      out = call(model: Config.refine_model, max_tokens: 1000, content: [{ type: "text", text: prompt }], schema: TEXT_SCHEMA)["text"].to_s.strip
      raise Error, FAIL_MESSAGE if out.empty?
      out
    end

    private

    def voice_block(profile)
      return "" if profile.to_s.strip.empty?
      "How I write (match this voice):\n<voice>\n#{profile.strip}\n</voice>\n\n"
    end

    def call(model:, max_tokens:, content:, schema:, effort: nil)
      output_config = { format_: { type: :json_schema, schema: schema } }
      output_config[:effort] = effort if effort
      message = self.class.client.messages.create(
        model: model.to_sym,
        max_tokens: max_tokens,
        system_: SYSTEM,
        output_config: output_config,
        messages: [{ role: "user", content: content }]
      )
      raise Error, FAIL_MESSAGE if message.stop_reason == :refusal || message.stop_reason == :max_tokens

      text = message.content.select { _1.type == :text }.map(&:text).join
      JSON.parse(text)
    rescue JSON::ParserError
      raise Error, FAIL_MESSAGE
    rescue Anthropic::Errors::RateLimitError, Anthropic::Errors::InternalServerError, Anthropic::Errors::APIConnectionError => e
      Cadence.logger.warn(event: "anthropic_unavailable", model: model, error: e.class.name)
      raise Error, "The writing service is busy right now. Try again in a moment."
    rescue Anthropic::Errors::APIStatusError => e
      Cadence.logger.error(event: "anthropic_error", model: model, status: e.status, error: e.message)
      raise Error, FAIL_MESSAGE
    end
  end
end

require_relative "test_helper"

class CryptoTest < Minitest::Test
  def test_round_trip_and_unique_ciphertext
    a = Cadence::Crypto.encrypt("secret-token")
    b = Cadence::Crypto.encrypt("secret-token")
    refute_equal a, b
    refute_includes a, "secret"
    assert_equal "secret-token", Cadence::Crypto.decrypt(a)
  end

  def test_tampering_is_detected
    blob = Base64.strict_decode64(Cadence::Crypto.encrypt("secret-token"))
    blob.setbyte(blob.bytesize - 1, blob.getbyte(blob.bytesize - 1) ^ 1)
    assert_raises(OpenSSL::Cipher::CipherError) { Cadence::Crypto.decrypt(Base64.strict_encode64(blob)) }
  end
end

class TweetLengthTest < Minitest::Test
  L = Cadence::TweetLength

  def test_plain_text
    assert_equal 5, L.weighted("hello")
    assert L.valid?("a" * 280)
    refute L.valid?("a" * 281)
    refute L.valid?("   ")
  end

  def test_urls_count_as_23
    assert_equal 23, L.weighted("https://example.com/a/very/long/path/that/goes/on/and/on")
    assert_equal 23 + 1, L.weighted("example.com.")
  end

  def test_emoji_and_cjk_count_double
    assert_equal 2, L.weighted("😀")
    assert_equal 2, L.weighted("👨‍👩‍👧") # one ZWJ sequence
    assert_equal 4, L.weighted("日本")
    assert_equal 1, L.weighted("é")
  end
end

class ScheduleTest < Minitest::Test
  include Fixtures

  def test_local_time_uses_user_time_zone
    user = make_user
    utc, note = Cadence::Schedule.parse(user, local: "2030-01-15T09:00")
    assert_equal Time.utc(2030, 1, 15, 14, 0), utc
    assert_nil note
  end

  def test_dst_gap_resolves_forward_with_note
    user = make_user
    utc, note = Cadence::Schedule.parse(user, local: "2030-03-10T02:30", now: Time.utc(2030, 1, 1))
    assert_equal Time.utc(2030, 3, 10, 7, 30), utc # 3:30 AM EDT
    assert_match(/daylight saving/, note)
  end

  def test_rejects_past_times
    user = make_user
    err = assert_raises(ArgumentError) { Cadence::Schedule.parse(user, scheduled_at: "2001-01-01T00:00:00Z") }
    assert_match(/already passed/, err.message)
  end
end

class DraftWriterTest < Minitest::Test
  include Fixtures

  def teardown
    Cadence::DraftWriter.client = nil
    super
  end

  def test_returns_three_drafts_and_drops_empty_ones
    Cadence::DraftWriter.client = FakeClaude.new(
      { drafts: [{ angle: "Story", text: "One" }, { angle: "Take", text: "  " }, { angle: "Q", text: "Two" }, { angle: "X", text: "Three" }] }
    )
    drafts = Cadence::DraftWriter.new.generate(context: "ctx", mood: "Chill")
    assert_equal %w[One Two Three], drafts.map { _1[:text] }
  end

  def test_sends_image_and_uses_draft_model
    fake = FakeClaude.new({ drafts: [{ angle: "A", text: "Nice view" }] })
    Cadence::DraftWriter.client = fake
    Cadence::DraftWriter.new.generate(context: "ctx", mood: "Chill", image: { data: "png", mime_type: "image/png" })
    req = fake.requests.first
    assert_equal :"claude-sonnet-5", req[:model]
    assert_equal "image", req[:messages][0][:content][0][:type]
    assert_equal :json_schema, req[:output_config][:format_][:type]
  end

  def test_too_long_draft_is_shortened_once_then_flagged
    long = "word " * 80
    Cadence::DraftWriter.client = FakeClaude.new({ drafts: [{ angle: "A", text: long }] }, { text: long })
    d = Cadence::DraftWriter.new.generate(context: "ctx", mood: "Chill").first
    assert d[:too_long]
  end

  def test_invalid_json_and_refusal_raise_friendly_error
    Cadence::DraftWriter.client = FakeClaude.new("not json", :refusal)
    2.times do
      err = assert_raises(Cadence::DraftWriter::Error) { Cadence::DraftWriter.new.generate(context: "c", mood: "m") }
      assert_equal Cadence::DraftWriter::FAIL_MESSAGE, err.message
    end
  end
end

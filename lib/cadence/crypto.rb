require "openssl"
require "base64"

module Cadence
  # AES-256-GCM for X tokens at rest. Output: base64(iv | tag | ciphertext).
  module Crypto
    IV_LEN = 12
    TAG_LEN = 16

    module_function

    def encrypt(plaintext, key: Config.encryption_key)
      return nil if plaintext.nil?
      cipher = OpenSSL::Cipher.new("aes-256-gcm").encrypt
      cipher.key = key
      iv = cipher.random_iv
      cipher.auth_data = ""
      ct = cipher.update(plaintext.to_s) + cipher.final
      Base64.strict_encode64(iv + cipher.auth_tag(TAG_LEN) + ct)
    end

    def decrypt(blob, key: Config.encryption_key)
      return nil if blob.nil?
      raw = Base64.strict_decode64(blob)
      decipher = OpenSSL::Cipher.new("aes-256-gcm").decrypt
      decipher.key = key
      decipher.iv = raw.byteslice(0, IV_LEN)
      decipher.auth_tag = raw.byteslice(IV_LEN, TAG_LEN)
      decipher.auth_data = ""
      decipher.update(raw.byteslice((IV_LEN + TAG_LEN)..)) + decipher.final
    end

    def digest(value) = OpenSSL::Digest::SHA256.hexdigest(value)
  end
end

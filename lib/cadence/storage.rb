require "fileutils"

module Cadence
  # Image storage on disk, outside the database. Swap this module for an S3
  # implementation with the same three methods to use object storage.
  module Storage
    module_function

    def root = File.expand_path(Config.storage_dir, File.expand_path("../..", __dir__))

    def write(path, bytes)
      full = resolve(path)
      FileUtils.mkdir_p(File.dirname(full))
      File.binwrite(full, bytes)
      path
    end

    def read(path) = File.binread(resolve(path))

    def delete(path)
      FileUtils.rm_f(resolve(path))
    end

    def resolve(path)
      full = File.expand_path(path, root)
      raise ArgumentError, "bad storage path" unless full.start_with?(root + File::SEPARATOR)
      full
    end
  end

  # Detects image type from magic bytes and reads dimensions from the header.
  module ImageInfo
    TYPES = { "image/jpeg" => "jpg", "image/png" => "png", "image/webp" => "webp", "image/gif" => "gif" }.freeze
    MAX_BYTES = 5 * 1024 * 1024

    module_function

    def inspect_bytes(b)
      b = b.b
      if b.start_with?("\x89PNG\r\n\x1A\n".b)
        ["image/png", *b.byteslice(16, 8).unpack("NN")]
      elsif b.start_with?("GIF87a", "GIF89a")
        ["image/gif", *b.byteslice(6, 4).unpack("vv")]
      elsif b.start_with?("RIFF") && b.byteslice(8, 4) == "WEBP"
        ["image/webp", *webp_size(b)]
      elsif b.start_with?("\xFF\xD8".b)
        ["image/jpeg", *jpeg_size(b)]
      end
    end

    def webp_size(b)
      case b.byteslice(12, 4)
      when "VP8X" then [1 + (b.byteslice(24, 3) + "\0").unpack1("V"), 1 + (b.byteslice(27, 3) + "\0").unpack1("V")]
      when "VP8 " then b.byteslice(26, 4).unpack("vv").map { _1 & 0x3fff }
      when "VP8L"
        bits = b.byteslice(21, 4).unpack1("V")
        [(bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1]
      else [nil, nil]
      end
    end

    def jpeg_size(b)
      i = 2
      while i < b.bytesize
        i += 1 while b.getbyte(i) == 0xFF
        marker = b.getbyte(i)
        len = b.byteslice(i + 1, 2)&.unpack1("n")
        return [nil, nil] unless len
        if (0xC0..0xCF).cover?(marker) && ![0xC4, 0xC8, 0xCC].include?(marker)
          h, w = b.byteslice(i + 4, 4).unpack("nn")
          return [w, h]
        end
        i += 1 + len
      end
      [nil, nil]
    end
  end
end

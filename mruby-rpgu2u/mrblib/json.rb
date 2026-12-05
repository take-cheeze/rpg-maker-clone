# A minimal JSON reader for the U2U data layer (game.rmu2uproject,
# data/System.json, data/MapInfos.json, data/P2dMap*.json, tileset
# settings.json, presets). mruby ships no JSON parser, and this gem must not
# pull in the regexp engine (excluded from the single-format builds, see
# build_config.rb) -- so this is a small recursive-descent reader over plain
# getbyte/byteslice, in the mruby/CRuby common subset like the rest of this
# gem: the same source runs under CRuby in scripts/rpgu2u/testbed_check.rb.
#
# Only what U2U writes is supported: objects, arrays, strings (with \" \\ \/
# \b \f \n \r \t and \uXXXX escapes, including surrogate pairs), numbers
# (integer, fraction, exponent), true/false/null. Duplicate object keys keep
# the last value, matching CRuby's JSON.parse. Anything else raises Error.
module U2u
  class Error < StandardError; end

  module JSON
    def self.parse(text)
      Reader.new(text).read_value
    end

    class Reader
      def initialize(text)
        @text = text
        @pos = 0
        @len = text.bytesize
      end

      def read_value
        skip_ws
        v = value
        skip_ws
        raise U2u::Error, "JSON: trailing data at #{@pos}" unless eof?
        v
      end

      private

      def eof?
        @pos >= @len
      end

      def peek
        eof? ? -1 : @text.getbyte(@pos)
      end

      def next_byte
        raise U2u::Error, "JSON: unexpected end at #{@pos}" if eof?
        b = @text.getbyte(@pos)
        @pos += 1
        b
      end

      def skip_ws
        loop do
          break if eof?
          b = @text.getbyte(@pos)
          break unless b == 0x20 || b == 0x09 || b == 0x0a || b == 0x0d
          @pos += 1
        end
      end

      def value
        case peek
        when 0x7b then object
        when 0x5b then array
        when 0x22 then string
        when 0x74 then literal("true", true)
        when 0x66 then literal("false", false)
        when 0x6e then literal("null", nil)
        else number
        end
      end

      def literal(word, val)
        word.each_byte do |b|
          raise U2u::Error, "JSON: bad literal at #{@pos}" unless next_byte == b
        end
        val
      end

      def object
        next_byte
        out = {}
        skip_ws
        if peek == 0x7d
          next_byte
          return out
        end
        loop do
          skip_ws
          raise U2u::Error, "JSON: expected string key at #{@pos}" unless peek == 0x22
          key = string
          skip_ws
          raise U2u::Error, "JSON: expected ':' at #{@pos}" unless next_byte == 0x3a
          skip_ws
          out[key] = value
          skip_ws
          case next_byte
          when 0x7d then break
          when 0x2c then next
          else raise U2u::Error, "JSON: expected ',' or '}' at #{@pos}"
          end
        end
        out
      end

      def array
        next_byte
        out = []
        skip_ws
        if peek == 0x5d
          next_byte
          return out
        end
        loop do
          skip_ws
          out.push value
          skip_ws
          case next_byte
          when 0x5d then break
          when 0x2c then next
          else raise U2u::Error, "JSON: expected ',' or ']' at #{@pos}"
          end
        end
        out
      end

      # One string starting at the opening quote, decoded to UTF-8 bytes.
      def string
        raise U2u::Error, "JSON: expected string at #{@pos}" unless next_byte == 0x22
        out = +"" # mutable buffer under both mruby and CRuby (# frozen literals)
        loop do
          b = next_byte
          case b
          when 0x22 then break
          when 0x5c then out << escape
          else
            if b < 0x20
              raise U2u::Error, "JSON: bare control byte #{b} at #{@pos}"
            end
            out << b.chr
          end
        end
        U2u.utf8(out)
      end

      def escape
        case next_byte
        when 0x22 then '"'
        when 0x5c then "\\"
        when 0x2f then "/"
        when 0x62 then "\b"
        when 0x66 then "\f"
        when 0x6e then "\n"
        when 0x72 then "\r"
        when 0x74 then "\t"
        when 0x75 then escape_unicode
        else raise U2u::Error, "JSON: bad escape at #{@pos}"
        end
      end

      # \uXXXX, folding a high/low surrogate pair the way CRuby's JSON does.
      def escape_unicode
        hi = hex4
        if hi >= 0xd800 && hi <= 0xdbff
          save = @pos
          if peek == 0x5c
            @pos += 1
            if peek == 0x75
              @pos += 1
              lo = hex4
              if lo >= 0xdc00 && lo <= 0xdfff
                hi = 0x10000 + ((hi - 0xd800) << 10) + (lo - 0xdc00)
              else
                @pos = save
              end
            else
              @pos = save
            end
          end
        end
        utf8_bytes(hi)
      end

      # The UTF-8 bytes of one codepoint, built byte by byte: mruby ships no
      # pack("U"), so this cannot go through Array#pack the way CRuby would.
      def utf8_bytes(cp)
        if cp < 0x80
          cp.chr
        elsif cp < 0x800
          (0xc0 | (cp >> 6)).chr + (0x80 | (cp & 0x3f)).chr
        elsif cp < 0x10000
          (0xe0 | (cp >> 12)).chr + (0x80 | ((cp >> 6) & 0x3f)).chr + (0x80 | (cp & 0x3f)).chr
        else
          (0xf0 | (cp >> 18)).chr + (0x80 | ((cp >> 12) & 0x3f)).chr +
            (0x80 | ((cp >> 6) & 0x3f)).chr + (0x80 | (cp & 0x3f)).chr
        end
      end

      def hex4
        v = 0
        4.times do
          b = next_byte
          d = b >= 0x30 && b <= 0x39 ? b - 0x30 : b >= 0x61 && b <= 0x66 ? b - 0x61 + 10 : b >= 0x41 && b <= 0x46 ? b - 0x41 + 10 : nil
          raise U2u::Error, "JSON: bad \\u escape at #{@pos}" if d.nil?
          v = v * 16 + d
        end
        v
      end

      # An integer, fraction or exponent number. mruby has no Float() factory
      # question here -- String#to_f exists -- but a bare `.5` or `5.` is not
      # valid JSON and raises, as does a leading `+` or leading-zero `01`.
      def number
        start = @pos
        @pos += 1 if peek == 0x2d
        int_start = @pos
        raise U2u::Error, "JSON: bad number at #{start}" if eof?
        b = peek
        raise U2u::Error, "JSON: bad number at #{start}" unless b >= 0x30 && b <= 0x39
        if b == 0x30
          @pos += 1
        else
          @pos += 1 while !eof? && (c = @text.getbyte(@pos)) >= 0x30 && c <= 0x39
        end
        is_float = false
        if !eof? && @text.getbyte(@pos) == 0x2e
          is_float = true
          @pos += 1
          frac_start = @pos
          @pos += 1 while !eof? && (c = @text.getbyte(@pos)) >= 0x30 && c <= 0x39
          raise U2u::Error, "JSON: bare '.' at #{start}" if @pos == frac_start
        end
        if !eof? && ((c = @text.getbyte(@pos)) == 0x65 || c == 0x45)
          is_float = true
          @pos += 1
          @pos += 1 if !eof? && ((c = @text.getbyte(@pos)) == 0x2b || c == 0x2d)
          exp_start = @pos
          @pos += 1 while !eof? && (c = @text.getbyte(@pos)) >= 0x30 && c <= 0x39
          raise U2u::Error, "JSON: bare exponent at #{start}" if @pos == exp_start
        end
        raw = @text.byteslice(start, @pos - start)
        is_float ? raw.to_f : raw.to_i
      end
    end
  end

  # Tag a UTF-8 byte string as such where the host distinguishes encodings
  # (CRuby); mruby strings are byte strings and need nothing.
  def self.utf8(s)
    s.respond_to?(:force_encoding) ? s.force_encoding("UTF-8") : s
  end
end

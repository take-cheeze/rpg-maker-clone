# frozen_string_literal: true

# What scripts use of Ruby's zlib, on the engine's own compressor (docs/rgss-dll.md): Deflate, Inflate and the
# checksums. The compressed bytes are not zlib's, but any zlib reads them. No released script uses its gzip files.
module Zlib
  NO_COMPRESSION = 0
  BEST_SPEED = 1
  BEST_COMPRESSION = 9
  DEFAULT_COMPRESSION = -1
  DEFAULT_STRATEGY = 0
  NO_FLUSH = 0
  SYNC_FLUSH = 2
  FULL_FLUSH = 3
  FINISH = 4
  DEF_MEM_LEVEL = 8
  MAX_MEM_LEVEL = 9
  MAX_WBITS = 15

  class Error < StandardError; end
  class DataError < Error; end
  class BufError < Error; end
  class StreamError < Error; end

  class << self
    def crc32(bytes = nil, sum = 0) = checksum(bytes, sum, true)
    def adler32(bytes = nil, sum = 1) = checksum(bytes, sum, false)
    def deflate(bytes, level = DEFAULT_COMPRESSION) = RGSS._deflate(bytes, level).b
    def inflate(bytes) = Inflate.inflate(bytes)

    private

    # The sums travel as four bytes: not every build has integers of 32 bits.
    def checksum(bytes, sum, crc)
      bytes ? RGSS._checksum(bytes, [sum].pack('N'), crc).unpack('N')[0] : sum
    end
  end

  # What a stream was given and gave. The compressor takes a whole text at once, so it all comes out at the end.
  class ZStream
    attr_reader :total_in, :total_out

    def initialize
      @input = ''.b
      @total_in = 0
      @total_out = 0
      @finished = false
      @closed = false
    end

    def finished? = @finished
    alias stream_end? finished?
    def closed? = @closed
    alias ended? closed?

    def close
      check_open
      @closed = true
      nil
    end
    alias end close

    private

    def check_open
      raise Error, 'stream is not ready' if @closed
    end

    def take(bytes)
      check_open
      return unless bytes

      @input << bytes.b
      @total_in += bytes.bytesize
    end

    def give(bytes)
      @input = ''.b
      @finished = true
      @total_out += bytes.bytesize
      bytes
    end
  end

  class Deflate < ZStream
    def self.deflate(bytes, level = DEFAULT_COMPRESSION) = Zlib.deflate(bytes, level)

    def initialize(level = nil, _wbits = nil, _memory = nil, _strategy = nil)
      super()
      @level = level || DEFAULT_COMPRESSION
    end

    def deflate(bytes, flush = NO_FLUSH)
      take(bytes)
      flush == FINISH ? finish : ''.b
    end

    def <<(bytes)
      take(bytes)
      self
    end

    def flush(_flush = SYNC_FLUSH) = ''.b

    def finish
      check_open
      @finished ? ''.b : give(Zlib.deflate(@input, @level))
    end
  end

  class Inflate < ZStream
    def self.inflate(bytes)
      stream = new
      text = stream.inflate(bytes) + stream.finish
      stream.close
      text
    end

    # Negative `wbits` are for data without zlib's header and checksum.
    def initialize(wbits = MAX_WBITS)
      super()
      @raw = wbits < 0
    end

    # The text once all of the data is there, and nothing before that.
    def inflate(bytes)
      take(bytes)
      return ''.b if @finished

      text = decoded
      text ? give(text) : ''.b
    end

    def <<(bytes)
      @kept = @kept.to_s.b + inflate(bytes)
      self
    end

    def finish
      check_open
      raise BufError, 'buffer error' unless @finished

      kept = @kept.to_s.b
      @kept = nil
      kept
    end

    private

    # Nil while data is missing. The checksum at the end tells: the decoder takes a text that stops early for a short one.
    def decoded
      return RGSS.zlib_inflate(@input).b if @raw
      return nil if @input.bytesize < 2

      method = @input.getbyte(0)
      raise DataError, 'incorrect header check' unless method & 15 == 8 && (method * 256 + @input.getbyte(1)) % 31 == 0

      text = RGSS.zlib_inflate(@input).b
      @input.include?([Zlib.adler32(text)].pack('N').b) ? text : nil
    rescue RGSS::RGSSError
      nil
    end
  end
end unless Object.const_defined?(:Zlib)

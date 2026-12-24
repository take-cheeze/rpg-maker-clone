# frozen_string_literal: true

# Marshal.load of an open file, which the stock load screen calls once for each object of a save. mruby-marshal takes its
# bytes with IO#getc, and that gives a whole UTF-8 character: bytes that happened to look like one were read as a single
# byte and the rest lost, so loading stopped at "Unsupported type".
module Marshal
  # What mruby-marshal calls on its source, over the rest of the file.
  class ByteSource
    attr_reader :taken

    def initialize(bytes)
      @bytes = bytes
      @taken = 0
    end

    def getc
      raise EOFError, "end of file reached" if @taken >= @bytes.bytesize

      @taken += 1
      @bytes.byteslice(@taken - 1, 1)
    end

    def ungetc(_byte)
      @taken -= 1
      nil
    end

    def read(length)
      @taken += length
      @bytes.byteslice(@taken - length, length) || ""
    end
  end

  class << self
    alias_method :_load_native, :load

    def load(source)
      return _load_native(source) if source.is_a?(String) || !source.respond_to?(:pos=)

      start = source.pos
      bytes = ByteSource.new(source.read)
      value = _load_native(bytes)
      source.pos = start + bytes.taken
      value
    end
  end
end

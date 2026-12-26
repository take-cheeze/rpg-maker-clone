# The engine's own save files: nil, booleans, integers, strings, symbols,
# arrays and hashes, each value prefixed with its kind and length. They are not
# NScripter's save*.dat, which this engine neither reads nor overwrites.
module NScr
  module Save
    MAGIC = "NSCR-SAVE 1\n".freeze

    def self.dump(value)
      parts = [MAGIC]
      put(value, parts)
      parts.join
    end

    def self.put(v, parts)
      if v.nil?
        parts << "n"
      elsif v == true
        parts << "t"
      elsif v == false
        parts << "f"
      elsif v.is_a?(Integer)
        parts << "i#{v};"
      elsif v.is_a?(String)
        parts << "s#{v.bytesize}:" << v
      elsif v.is_a?(Symbol)
        name = v.to_s
        parts << "y#{name.bytesize}:" << name
      elsif v.is_a?(Array)
        parts << "a#{v.size}:"
        v.each { |item| put(item, parts) }
      elsif v.is_a?(Hash)
        parts << "h#{v.size}:"
        v.each do |key, item|
          put(key, parts)
          put(item, parts)
        end
      else
        raise Error, "#{v.class} cannot be saved"
      end
    end

    def self.load(data)
      raise Error, "not a save file" unless data.start_with?(MAGIC)
      Reader.new(data, MAGIC.bytesize).value
    end

    class Reader
      def initialize(data, pos)
        @data = data
        @pos = pos
        @size = data.bytesize
      end

      def value
        raise Error, "save file ends early" if @pos >= @size
        kind = @data.getbyte(@pos)
        @pos += 1
        case kind
        when 0x6e
          nil
        when 0x74
          true
        when 0x66
          false
        when 0x69
          number(0x3b)
        when 0x73
          bytes(number(0x3a))
        when 0x79
          bytes(number(0x3a)).to_sym
        when 0x61
          Array.new(number(0x3a)) { value }
        when 0x68
          out = {}
          number(0x3a).times do
            key = value
            out[key] = value
          end
          out
        else
          raise Error, "save file: unknown value kind #{kind}"
        end
      end

      private

      def number(stop)
        from = @pos
        @pos += 1 while @pos < @size && @data.getbyte(@pos) != stop
        raise Error, "save file ends early" if @pos >= @size
        v = @data.byteslice(from, @pos - from).to_i
        @pos += 1
        v
      end

      def bytes(n)
        raise Error, "save file ends early" if n < 0 || @pos + n > @size
        s = @data.byteslice(@pos, n)
        @pos += n
        s
      end
    end

    # Save files in the game directory.
    class Files
      def initialize(dir)
        @dir = dir
      end

      def read(name)
        path = File.join(@dir, name)
        return nil unless File.exist?(path)
        File.open(path, "rb") { |f| f.read }
      end

      def write(name, data)
        File.open(File.join(@dir, name), "wb") { |f| f.write(data) }
      end
    end
  end
end

# NScripter's archives: arc.sar (stored files), arc.nsa / arc1.nsa ..
# (stored, LZSS, or SPB bitmaps; integers big-endian) and 00.ns2 / 01.ns2 ..
# (stored files, sizes little-endian).
module NScr
  class Archive
    STORED = 0
    SPB = 1
    LZSS = 2
    NBZ = 4

    Entry = Struct.new(:name, :type, :offset, :size, :original_size)

    attr_reader :entries, :path

    # Every archive of a game directory, in lookup order.
    def self.open_all(dir)
      names = ["arc.sar", "arc.nsa"]
      (1..9).each { |i| names << "arc#{i}.nsa" }
      # numbered without a gap
      (0..99).each do |i|
        name = i < 10 ? "0#{i}.ns2" : "#{i}.ns2"
        break if NScr.find_file(dir, name).nil?
        names << name
      end
      found = []
      names.each do |name|
        path = NScr.find_file(dir, name)
        next if path.nil?
        begin
          found << new(path)
        rescue Error => e
          $stderr.puts "[NSCR] #{name}: #{e.message}"
        end
      end
      found
    end

    def initialize(path)
      @path = path
      @sar = path.downcase.end_with?(".sar")
      @entries = {}
      File.open(path, "rb") do |f|
        if path.downcase.end_with?(".ns2")
          read_ns2(f)
          next
        end
        head = f.read(6)
        raise Error, "truncated header" if head.nil? || head.bytesize < 6
        count = Archive.u16(head, 0)
        base = Archive.u32(head, 2)
        raise Error, "header of #{base} bytes" if base < 6
        index = f.read(base - 6)
        raise Error, "truncated index" if index.nil? || index.bytesize < base - 6
        read_index(index, count, base)
      end
    end

    def self.u16(s, i)
      (s.getbyte(i) << 8) | s.getbyte(i + 1)
    end

    # Multiplied, not shifted: past 2 GiB the value is a bignum where mrb_int
    # is 32-bit, which arithmetic takes but a shift into the sign bit does not.
    def self.u32(s, i)
      s.getbyte(i) * 0x100_0000 + (s.getbyte(i + 1) << 16) + (s.getbyte(i + 2) << 8) + s.getbyte(i + 3)
    end

    def self.u32le(s, i)
      s.getbyte(i + 3) * 0x100_0000 + (s.getbyte(i + 2) << 16) + (s.getbyte(i + 1) << 8) + s.getbyte(i)
    end

    # Archive names are compared upper-cased with `\` separators.
    def self.key(name)
      name.tr("/", "\\").upcase
    end

    def entry(name)
      @entries[Archive.key(name)]
    end

    # The file's bytes, decompressed (an SPB as a 24-bit BMP), or nil when the
    # archive has no such file. NBZ (bzip2 audio) is not decoded.
    def read(name)
      e = entry(name)
      return nil if e.nil?
      data = File.open(@path, "rb") do |f|
        f.seek(e.offset)
        f.read(e.size)
      end
      raise Error, "#{e.name}: truncated" if data.nil? || data.bytesize < e.size
      case e.type
      when STORED
        data
      when LZSS
        Archive.decode_lzss(data, e.original_size)
      when SPB
        Archive.decode_spb(data)
      else
        raise Error, "#{e.name}: compression type #{e.type} is not supported"
      end
    end

    private

    def read_index(index, count, base)
      pos = 0
      n = index.bytesize
      tail = @sar ? 8 : 13
      count.times do
        stop = pos
        stop += 1 while stop < n && index.getbyte(stop) != 0
        raise Error, "truncated index" if stop + 1 + tail > n
        name = NScr.sjis_to_utf8(index.byteslice(pos, stop - pos))
        pos = stop + 1
        type = STORED
        unless @sar
          type = index.getbyte(pos)
          pos += 1
        end
        offset = Archive.u32(index, pos) + base
        size = Archive.u32(index, pos + 4)
        original = @sar ? size : Archive.u32(index, pos + 8)
        pos += @sar ? 8 : 12
        add(name, type, offset, size, original)
      end
    end

    # The header's size, then `"name"` and a size per file; the files follow
    # the header in that order.
    def read_ns2(f)
      head = f.read(4)
      raise Error, "truncated header" if head.nil? || head.bytesize < 4
      base = Archive.u32le(head, 0)
      raise Error, "header of #{base} bytes" if base < 4
      index = f.read(base - 4)
      raise Error, "truncated index" if index.nil? || index.bytesize < base - 4
      n = index.bytesize
      pos = 0
      offset = base
      while pos < n && index.getbyte(pos) == 0x22
        stop = pos + 1
        stop += 1 while stop < n && index.getbyte(stop) != 0x22
        raise Error, "truncated index" if stop + 5 > n
        name = NScr.sjis_to_utf8(index.byteslice(pos + 1, stop - pos - 1))
        size = Archive.u32le(index, stop + 1)
        pos = stop + 5
        add(name, STORED, offset, size, size)
        offset += size
      end
    end

    def add(name, type, offset, size, original)
      # a stored .spb / .nbz is still that format
      if type == STORED
        lower = name.downcase
        type = SPB if lower.end_with?(".spb")
        type = NBZ if lower.end_with?(".nbz")
      end
      @entries[Archive.key(name)] = Entry.new(name, type, offset, size, original)
    end

    # MSB-first bit reader over a String.
    class Bits
      def initialize(data)
        @data = data
        @pos = 0
        @size = data.bytesize
        @byte = 0
        @left = 0
      end

      def get(n)
        v = 0
        while n > 0
          if @left == 0
            raise Error, "compressed data ends early" if @pos >= @size
            @byte = @data.getbyte(@pos)
            @pos += 1
            @left = 8
          end
          @left -= 1
          v = (v << 1) | ((@byte >> @left) & 1)
          n -= 1
        end
        v
      end
    end

    # A 256-byte window written from 239; a 0 flag copies 2..17 bytes from
    # an absolute window offset.
    def self.decode_lzss(data, size)
      bits = Bits.new(data)
      window = Array.new(256, 0)
      r = 239
      out = "\0" * size
      count = 0
      while count < size
        if bits.get(1) == 1
          c = bits.get(8)
          out.setbyte(count, c)
          count += 1
          window[r] = c
          r = (r + 1) & 255
        else
          from = bits.get(8)
          len = bits.get(4) + 2
          k = 0
          while k < len
            c = window[(from + k) & 255]
            if count < size
              out.setbyte(count, c)
              count += 1
            end
            window[r] = c
            r = (r + 1) & 255
            k += 1
          end
        end
      end
      out
    end

    # SPB: three delta-coded planes (blue, green, red), each walked in
    # serpentine row order from the top row. Returns a bottom-up 24-bit BMP.
    def self.decode_spb(data)
      raise Error, "SPB: truncated" if data.bytesize < 4
      width = u16(data, 0)
      height = u16(data, 2)
      raise Error, "SPB: #{width}x#{height}" if width == 0 || height == 0
      pad = (4 - (width * 3) % 4) % 4
      row = width * 3 + pad
      total = row * height + 54
      out = "\0" * total
      bmp_header(out, width, height, total)
      bits = Bits.new(data.byteslice(4, data.bytesize - 4))
      pixels = width * height
      plane = Array.new(pixels + 4, 0)
      3.times do |channel|
        c = bits.get(8)
        plane[0] = c
        count = 1
        while count < pixels
          n = bits.get(3)
          if n == 0
            4.times do
              plane[count] = c
              count += 1
            end
            next
          end
          m = n == 7 ? bits.get(1) + 1 : n + 2
          4.times do
            if m == 8
              c = bits.get(8)
            else
              k = bits.get(m)
              c = (k & 1) == 1 ? c + (k >> 1) + 1 : c - (k >> 1)
              c &= 255
            end
            plane[count] = c
            count += 1
          end
        end
        src = 0
        height.times do |j|
          at = 54 + row * (height - 1 - j) + channel
          if (j & 1) == 0
            width.times do |x|
              out.setbyte(at + x * 3, plane[src])
              src += 1
            end
          else
            x = width - 1
            while x >= 0
              out.setbyte(at + x * 3, plane[src])
              src += 1
              x -= 1
            end
          end
        end
      end
      out
    end

    def self.bmp_header(out, width, height, total)
      out.setbyte(0, 0x42)
      out.setbyte(1, 0x4d)
      le32(out, 2, total)
      out.setbyte(10, 54)
      out.setbyte(14, 40)
      le32(out, 18, width)
      le32(out, 22, height)
      out.setbyte(26, 1)
      out.setbyte(28, 24)
      le32(out, 34, total - 54)
    end

    def self.le32(out, at, v)
      out.setbyte(at, v & 255)
      out.setbyte(at + 1, (v >> 8) & 255)
      out.setbyte(at + 2, (v >> 16) & 255)
      out.setbyte(at + 3, (v >> 24) & 255)
    end
  end

  # The game's archives as one RGSS.asset_archive: the loaders ask it for a
  # name after the loose file misses.
  class Assets
    def initialize(archives)
      @archives = archives
    end

    def read(name)
      @archives.each do |archive|
        next if archive.entry(name).nil?
        return archive.read(name)
      end
      nil
    end
  end
end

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
    # key: the script's key table, which its arc.___ files need too.
    def self.open_all(dir, key = nil)
      ext = key.nil? ? "nsa" : "___"
      names = ["arc.sar", "arc.#{ext}"]
      (1..9).each { |i| names << "arc#{i}.#{ext}" }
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
          found << new(path, path.end_with?(".___") ? key : nil)
        rescue Error => e
          $stderr.puts "[NSCR] #{name}: #{e.message}"
        end
      end
      found
    end

    def initialize(path, key = nil)
      @path = path
      @key = key
      @sar = path.downcase.end_with?(".sar")
      size = File.size(path)
      # The script's `ns2` / `ns3` put one or two bytes before the header;
      # the first prefix whose index stays inside the file is the one.
      failure = nil
      3.times do |skip|
        begin
          read_header(skip)
          over = @entries.values.find { |e| e.offset + e.size > size }
          raise Error, "#{over.name} runs past the end" unless over.nil?
          return
        rescue Error => e
          failure ||= e
        end
      end
      raise failure
    end

    def read_header(skip)
      @entries = {}
      File.open(@path, "rb") do |f|
        f.seek(skip)
        if @path.downcase.end_with?(".ns2")
          read_ns2(f, skip)
          next
        end
        head = read_keyed(f, 6)
        raise Error, "truncated header" if head.nil? || head.bytesize < 6
        count = Archive.u16(head, 0)
        base = Archive.u32(head, 2)
        raise Error, "header of #{base} bytes" if base < 6
        index = read_keyed(f, base - 6)
        raise Error, "truncated index" if index.nil? || index.bytesize < base - 6
        read_index(index, count, base + skip)
      end
    end

    def read_keyed(f, count)
      data = f.read(count)
      data.nil? || @key.nil? ? data : NScr.map_bytes(data, @key)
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
    # archive has no such file. An NBZ comes back as the sound it packs.
    def read(name)
      e = entry(name)
      return nil if e.nil?
      data = File.open(@path, "rb") do |f|
        f.seek(e.offset)
        f.read(e.size)
      end
      raise Error, "#{e.name}: truncated" if data.nil? || data.bytesize < e.size
      # an NBZ is packed as it is, key or not
      data = NScr.map_bytes(data, @key) unless @key.nil? || e.type == NBZ
      case e.type
      when STORED
        # `soundpressplgin "nbzplgin.dll|WAV"`: an NBZ under another name
        packed = data.bytesize > 8 && data.byteslice(4, 3) == "BZh"
        packed ? Bzip2.decode(data, 4, Archive.u32(data, 0)) : data
      when LZSS
        Archive.decode_lzss(data, e.original_size)
      when SPB
        Archive.decode_spb(data)
      when NBZ
        # the decoded size, big-endian, then a bzip2 stream
        raise Error, "#{e.name}: truncated" if data.bytesize < 4
        Bzip2.decode(data, 4, Archive.u32(data, 0))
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
    def read_ns2(f, skip)
      head = f.read(4)
      raise Error, "truncated header" if head.nil? || head.bytesize < 4
      base = Archive.u32le(head, 0)
      raise Error, "header of #{base} bytes" if base < 4
      index = f.read(base - 4)
      raise Error, "truncated index" if index.nil? || index.bytesize < base - 4
      n = index.bytesize
      pos = 0
      offset = base + skip
      raise Error, "no index" if n > 0 && index.getbyte(0) != 0x22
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
      # a sound the script names by its real extension may be packed as .nbz
      dot = name.rindex(".")
      packed = dot.nil? || name.downcase.end_with?(".nbz") ? nil : name.byteslice(0, dot) + ".nbz"
      [name, packed].each do |n|
        next if n.nil?
        @archives.each do |archive|
          next if archive.entry(n).nil?
          return archive.read(n)
        end
      end
      nil
    end
  end

  # bzip2, for NBZ sounds. Block checksums are not verified; the caller's
  # expected size is.
  module Bzip2
    RUN_A = 0
    RUN_B = 1
    GROUP = 50
    MAX_LEN = 20

    class Bits
      def initialize(data, pos)
        @data = data
        @pos = pos
        @n = data.bytesize
        @acc = 0
        @left = 0
      end

      # count <= 24, so the accumulator stays under 32 bits
      def read(count)
        while @left < count
          raise Error, "bzip2: truncated" if @pos >= @n
          @acc = (@acc << 8) | @data.getbyte(@pos)
          @pos += 1
          @left += 8
        end
        @left -= count
        v = @acc >> @left
        @acc &= (1 << @left) - 1
        v
      end

      def bit
        read(1)
      end
    end

    # data from `pos` is a bzip2 stream of `size` decoded bytes.
    def self.decode(data, pos, size)
      bits = Bits.new(data, pos)
      raise Error, "bzip2: no header" unless bits.read(24) == 0x425a68
      level = bits.read(8) - 0x30
      raise Error, "bzip2: block size #{level}" if level < 1 || level > 9
      out = "\0" * size
      at = 0
      loop do
        hi = bits.read(24)
        lo = bits.read(24)
        break if hi == 0x177245 && lo == 0x385090
        raise Error, "bzip2: bad block" unless hi == 0x314159 && lo == 0x265359
        at = block(bits, level * 100_000, out, at)
      end
      raise Error, "bzip2: #{at} bytes of #{size}" unless at == size
      out
    end

    def self.block(bits, max, out, at)
      bits.read(16)
      bits.read(16)
      raise Error, "bzip2: randomised blocks are not supported" if bits.bit == 1
      orig = bits.read(24)
      used = bits.read(16)
      seq = []
      16.times do |i|
        next if used & (0x8000 >> i) == 0
        map = bits.read(16)
        16.times { |j| seq << i * 16 + j unless map & (0x8000 >> j) == 0 }
      end
      alpha = seq.size + 2
      groups = bits.read(3)
      raise Error, "bzip2: #{groups} tables" if groups < 2 || groups > 6
      count = bits.read(15)
      order = (0...groups).to_a
      selectors = Array.new(count) do
        j = 0
        j += 1 while bits.bit == 1 && j < groups
        raise Error, "bzip2: bad selector" if j >= groups
        order.insert(0, order.delete_at(j))[0]
      end
      tables = Array.new(groups) { table(bits, alpha) }

      tt = []
      eob = alpha - 1
      run = 0
      weight = 1
      left = 0
      sel = 0
      tab = nil
      loop do
        if left == 0
          raise Error, "bzip2: out of selectors" if sel >= count
          tab = tables[selectors[sel]]
          sel += 1
          left = GROUP
        end
        left -= 1
        sym = symbol(bits, tab)
        if sym <= RUN_B
          run += weight << sym
          weight <<= 1
          next
        end
        if run > 0
          raise Error, "bzip2: block overrun" if tt.size + run > max
          b = seq[0]
          run.times { tt << b }
          run = 0
          weight = 1
        end
        break if sym == eob
        raise Error, "bzip2: block overrun" if tt.size >= max
        b = seq.delete_at(sym - 1)
        raise Error, "bzip2: bad symbol" if b.nil?
        seq.insert(0, b)
        tt << b
      end
      n = tt.size
      raise Error, "bzip2: bad origin" if orig >= n

      # the inverse Burrows-Wheeler transform
      starts = Array.new(256, 0)
      tt.each { |b| starts[b] += 1 }
      sum = 0
      256.times do |b|
        c = starts[b]
        starts[b] = sum
        sum += c
      end
      nxt = Array.new(n, 0)
      n.times do |i|
        b = tt[i]
        nxt[starts[b]] = i
        starts[b] += 1
      end
      # and the run-length layer: four equal bytes, then how many more
      limit = out.bytesize
      p = nxt[orig]
      last = -1
      same = 0
      n.times do
        b = tt[p]
        p = nxt[p]
        if same == 4
          raise Error, "bzip2: more than the expected size" if at + b > limit
          b.times do
            out.setbyte(at, last)
            at += 1
          end
          same = 0
          last = -1
          next
        end
        raise Error, "bzip2: more than the expected size" if at >= limit
        out.setbyte(at, b)
        at += 1
        if b == last
          same += 1
        else
          last = b
          same = 1
        end
      end
      at
    end

    # One Huffman table: [shortest length, limit, base, symbols in code order].
    def self.table(bits, alpha)
      lengths = []
      len = bits.read(5)
      alpha.times do
        loop do
          raise Error, "bzip2: code length #{len}" if len < 1 || len > MAX_LEN
          break if bits.bit == 0
          len += bits.bit == 0 ? 1 : -1
        end
        lengths << len
      end
      low = lengths.min
      high = lengths.max
      perm = []
      (low..high).each { |l| lengths.each_with_index { |v, sym| perm << sym if v == l } }
      base = Array.new(MAX_LEN + 3, 0)
      lengths.each { |l| base[l + 1] += 1 }
      (1...base.size).each { |i| base[i] += base[i - 1] }
      limit = Array.new(MAX_LEN + 2, 0)
      vec = 0
      (low..high).each do |l|
        vec += base[l + 1] - base[l]
        limit[l] = vec - 1
        vec <<= 1
      end
      ((low + 1)..high).each { |l| base[l] = ((limit[l - 1] + 1) << 1) - base[l] }
      [low, limit, base, perm, high]
    end

    def self.symbol(bits, tab)
      len = tab[0]
      vec = bits.read(len)
      while vec > tab[1][len]
        len += 1
        raise Error, "bzip2: bad code" if len > tab[4]
        vec = (vec << 1) | bits.bit
      end
      tab[3][vec - tab[2][len]]
    end
  end
end

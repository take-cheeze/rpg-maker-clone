# NScripter script loading: the script files of a game directory, decoded to
# UTF-8 lines with their labels. Byte-level parsing throughout, no Regexp.
module NScr
  class Error < StandardError; end

  # mruby has no String#encode; mruby-lcf's native transcoder does it.
  def self.sjis_to_utf8(s)
    LCF.cp932_to_utf8(s)
  end

  # A translation may be saved as UTF-8. Japanese text in cp932 does not read
  # as UTF-8, so bytes that do, beyond ASCII, are taken to be it.
  def self.utf8_script?(s)
    i = 0
    n = s.bytesize
    wide = false
    while i < n
      b = s.getbyte(i)
      i += 1
      next if b < 0x80
      more = b >= 0xc2 && b <= 0xdf ? 1 : b >= 0xe0 && b <= 0xef ? 2 : b >= 0xf0 && b <= 0xf4 ? 3 : 0
      return false if more == 0 || i + more > n
      more.times do
        c = s.getbyte(i)
        return false if c < 0x80 || c > 0xbf
        i += 1
      end
      wide = true
    end
    wide
  end

  def self.script_to_utf8(bytes)
    bom = bytes.getbyte(0) == 0xef && bytes.getbyte(1) == 0xbb && bytes.getbyte(2) == 0xbf
    bytes = bytes.byteslice(3, bytes.bytesize - 3) if bom
    text = utf8_script?(bytes) ? bytes : sjis_to_utf8(bytes)
    # some scripts end their lines with a lone CR
    text.include?("\n") ? text : text.tr("\r", "\n")
  end

  def self.map_bytes(bytes, table)
    out = bytes.dup
    i = 0
    n = out.bytesize
    while i < n
      out.setbyte(i, table[out.getbyte(i)])
      i += 1
    end
    out
  end

  # The real path of `rel` under `dir`, matching each component without regard
  # to case and taking `\` as a separator (scripts are written on Windows), or
  # nil.
  def self.find_file(dir, rel)
    path = dir
    rel.tr("\\", "/").split("/").each do |part|
      next if part.empty? || part == "."
      return nil if part == ".."
      name = entry_named(path, part)
      return nil if name.nil?
      path = "#{path}/#{name}"
    end
    path == dir ? nil : path
  end

  # Listings by directory: assets do not change while a game runs.
  @listings = {}

  def self.entry_named(dir, name)
    return name if File.exist?("#{dir}/#{name}")
    listing = @listings[dir]
    if listing.nil?
      listing = {}
      if File.directory?(dir)
        Dir.foreach(dir) do |e|
          listing[e.downcase] = e
        end
      end
      @listings[dir] = listing
    end
    listing[name.downcase]
  end

  # What a game's DLL calls answer, from the dll.txt a player can put beside the
  # script, in ONScripter's format: `[name.dll]`, then `ret = 1` and
  # `str = "text"`.
  module DllResults
    FILE = "dll.txt".freeze

    # { "name.dll" => [ret, str] }
    def self.parse(text)
      out = {}
      entry = nil
      text.split("\n").each do |line|
        line = line.strip
        if line.start_with?("[")
          stop = line.index("]")
          next if stop.nil?
          name = line[1, stop - 1].downcase
          # the first section of a name counts
          entry = [0, ""]
          out[name] = entry unless out.key?(name)
          next
        end
        eq = line.index("=")
        next if entry.nil? || eq.nil?
        key = line[0, eq].strip
        value = line[eq + 1, line.size - eq - 1].strip
        if key == "ret"
          entry[0] = value.to_i
        elsif key == "str"
          from = value.index("\"")
          next if from.nil?
          value = value[from + 1, value.size - from - 1]
          to = value.index("\"")
          entry[1] = to.nil? ? value : value[0, to]
        end
      end
      out
    end

    def self.load(dir)
      path = dir.nil? ? nil : NScr.find_file(dir, FILE)
      path.nil? ? {} : parse(NScr.sjis_to_utf8(File.open(path, "rb") { |f| f.read }))
    end

    # `path\\name.dll/args` -> "name.dll"
    def self.name_of(call)
      slash = call.index("/")
      name = slash.nil? ? call : call[0, slash]
      back = name.rindex("\\")
      name = name[back + 1, name.size - back - 1] unless back.nil?
      name.downcase
    end
  end

  class Script
    # nscript.dat is the script with every byte XORed with this.
    DAT_KEY = 0x84
    # nscr_sec.dat is XORed with these in turn.
    SEC_KEY = [0x79, 0x57, 0x0d, 0x80, 0x04].freeze
    DEFAULT_GLOBAL_BORDER = 200

    attr_reader :lines, :labels, :width, :height, :global_border, :sources
    # The byte table of a game keyed by its EXE (nscript.___, arc.___), or nil.
    attr_accessor :key_table

    # The folder `nsadir` names for the archives, or nil. They are opened
    # before the script runs, so its line is looked for here.
    def archive_dir
      @lines.each do |line|
        s = line.strip
        next unless s.start_with?("nsadir")
        from = s.index("\"")
        to = from.nil? ? nil : s.index("\"", from + 1)
        return s.byteslice(from + 1, to - from - 1) unless to.nil?
      end
      nil
    end

    # True when `dir` holds a script this loader reads.
    def self.project?(dir)
      !source_paths(dir).empty?
    end

    # 0.txt .. 9999.txt in order, else
    # nscr_sec.dat, nscript.___ or nscript.dat.
    def self.source_paths(dir)
      # Ponscripter's UTF-8 scripts come before the others
      paths = numbered_paths(dir, ".utf")
      paths = numbered_paths(dir, ".txt") if paths.empty?
      return paths unless paths.empty?
      dat = NScr.find_file(dir, "nscr_sec.dat") || NScr.find_file(dir, "nscript.___") ||
            NScr.find_file(dir, "pscript.dat") || NScr.find_file(dir, "nscript.dat")
      dat.nil? ? [] : [dat]
    end

    # Numbers may start with zeros; of two spellings the shorter one counts.
    # A lone number past 99 (a `2024.txt`) does not make a folder a game.
    def self.numbered_paths(dir, ext)
      found = {}
      return [] unless File.directory?(dir)
      Dir.foreach(dir) do |e|
        next unless e.bytesize > 4 && e.bytesize <= 8 && e.downcase.end_with?(ext)
        stem = e.byteslice(0, e.bytesize - 4)
        next unless stem.bytes.all? { |b| b >= 0x30 && b <= 0x39 }
        no = stem.to_i
        found[no] = e if !found.key?(no) || found[no].size > e.size
      end
      numbers = found.keys.sort
      return [] if numbers.empty? || numbers[0] > 99
      numbers.map { |no| "#{dir}/#{found[no]}" }
    end

    def self.load(dir)
      paths = source_paths(dir)
      raise Error, "#{dir}: no 0.utf, 0.txt .. 9999.txt, nscr_sec.dat, nscript.___, pscript.dat or nscript.dat" if paths.empty?
      key = nil
      text = ""
      paths.each do |path|
        bytes = File.open(path, "rb") { |f| f.read }
        lower = path.downcase
        if lower.end_with?("nscr_sec.dat")
          bytes = decode_sec(bytes)
        elsif lower.end_with?(".___")
          key = exe_key(dir, bytes)
          bytes = decode_dat(NScr.map_bytes(bytes, key))
        elsif lower.end_with?(".dat")
          bytes = decode_dat(bytes)
        end
        text << NScr.script_to_utf8(bytes)
        text << "\n"
      end
      script = new(text, paths)
      script.key_table = key
      script
    end

    # The table of the game's EXE under which `bytes` reads as a script.
    def self.exe_key(dir, bytes)
      names = []
      Dir.foreach(dir) { |e| names << e if e.downcase.end_with?(".exe") }
      names.sort.each do |name|
        table = key_table(File.open("#{dir}/#{name}", "rb") { |f| f.read })
        next if table.nil?
        text = decode_dat(NScr.map_bytes(bytes, table))
        return table if text.downcase.include?("*define")
      end
      raise Error, "#{dir}: nscript.___ needs the game's own EXE beside it as its key"
    end

    # An EXE's key: its first run of 256 different bytes, inverted. nil when
    # it has none.
    def self.key_table(exe)
      last = Array.new(256, -1)
      from = 0
      i = 0
      n = exe.bytesize
      while i < n
        b = exe.getbyte(i)
        from = last[b] + 1 if last[b] >= from
        last[b] = i
        if i - from == 255
          table = Array.new(256, 0)
          256.times { |k| table[exe.getbyte(from + k)] = k }
          return table
        end
        i += 1
      end
      nil
    end

    def self.decode_dat(bytes)
      out = bytes.dup
      i = 0
      n = out.bytesize
      while i < n
        out.setbyte(i, out.getbyte(i) ^ DAT_KEY)
        i += 1
      end
      out
    end

    def self.decode_sec(bytes)
      out = bytes.dup
      i = 0
      n = out.bytesize
      while i < n
        out.setbyte(i, out.getbyte(i) ^ SEC_KEY[i % 5])
        i += 1
      end
      out
    end

    # text: the whole script, UTF-8.
    def initialize(text, sources = [])
      @sources = sources
      @lines = text.split("\n")
      @labels = {}
      @width = 640
      @height = 480
      @global_border = DEFAULT_GLOBAL_BORDER
      @lines.each_with_index do |line, i|
        line = line.byteslice(0, line.bytesize - 1) if line.end_with?("\r")
        @lines[i] = line
        name = Script.label_of(line)
        @labels[name] = i if !name.nil? && !@labels.key?(name)
      end
      read_header(@lines[0]) unless @lines.empty?
    end

    # The label a line defines (lower case, without its `*`), or nil.
    def self.label_of(line)
      i = 0
      n = line.bytesize
      i += 1 while i < n && (line.getbyte(i) == 0x20 || line.getbyte(i) == 0x09)
      return nil unless i < n && line.getbyte(i) == 0x2a
      j = i + 1
      j += 1 while j < n && Script.ident_byte?(line.getbyte(j))
      j == i + 1 ? nil : line.byteslice(i + 1, j - i - 1).downcase
    end

    def self.ident_byte?(b)
      (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a) || b == 0x5f
    end

    private

    # The first line may be `;mode800`, `;value1000` or both, comma separated,
    # or the newer `;$V2000G1000S800,600L10000`.
    def read_header(line)
      return unless line.start_with?(";")
      return read_dollar_header(line) if line.start_with?(";$")
      line[1, line.size - 1].split(",").each do |part|
        word = part.strip.downcase
        if word.start_with?("mode")
          case word[4, word.size - 4].to_i
          when 800
            @width = 800
            @height = 600
          when 400
            @width = 400
            @height = 300
          when 320
            @width = 320
            @height = 240
          end
        elsif word.start_with?("value")
          @global_border = word[5, word.size - 5].to_i
        end
      end
    end

    # G is the global border and S the screen's width and height; the other
    # letters size tables this engine does not need.
    def read_dollar_header(line)
      i = 2
      n = line.bytesize
      while i < n
        letter = line.getbyte(i) | 0x20
        i += 1
        values = []
        loop do
          from = i
          i += 1 while i < n && line.getbyte(i) >= 0x30 && line.getbyte(i) <= 0x39
          values << line.byteslice(from, i - from).to_i
          break unless i < n && line.getbyte(i) == 0x2c
          i += 1
        end
        if letter == 0x67
          @global_border = values[0]
        elsif letter == 0x73 && values.size >= 2 && values[0] > 0 && values[1] > 0
          @width = values[0]
          @height = values[1]
        end
      end
    end
  end
end

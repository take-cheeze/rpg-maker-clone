# The fonts a Ponscripter script names: loose, under fonts/, or packed in an
# archive, from which they are copied out beside the saves to be loaded.
module NScr
  class Fonts
    def initialize(dir)
      @dir = dir
      @paths = {}
      @widths = {}
      @probe = nil
    end

    # Sets `font` to draw `face`: [file, size, italic, bold].
    def apply(font, face)
      path = path_of(face[0])
      font.path = path
      font.size = face[1]
      font.italic = path.nil? && face[2]
      font.bold = path.nil? && face[3]
    end

    def width(ch, face)
      key = "#{face[0]} #{face[1]} #{face[2]} #{face[3]} #{ch}"
      @widths[key] ||= measure(ch, face)
    end

    def path_of(name)
      return @paths[name] if @paths.key?(name)
      @paths[name] = locate(name)
    end

    private

    def measure(ch, face)
      @probe ||= RGSS::Bitmap.new(1, 1)
      apply(@probe.font, face)
      @probe.text_size(ch).width
    end

    def locate(name)
      found = NScr.find_file(@dir, name) || NScr.find_file(@dir, "fonts/#{name}")
      return found unless found.nil?
      archive = RGSS.asset_archive
      return nil if archive.nil?
      bytes = archive.read(name) || archive.read("fonts/#{name}")
      return nil if bytes.nil?
      copy = "#{@dir}/nscr_font_#{File.basename(name.tr("\\", "/"))}"
      File.open(copy, "wb") { |f| f.write(bytes) } unless File.exist?(copy)
      copy
    rescue SystemCallError => e
      $stderr.puts "[NSCR] font #{name}: #{e.message}"
      nil
    end
  end
end

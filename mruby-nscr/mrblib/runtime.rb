# The NScripter runtime shell: boots a game directory (0.txt .. 99.txt or
# nscript.dat) and plays its script -- the role `class RenpyVN` plays for
# Ren'Py. NScr::Interpreter runs the commands; this draws what it queues.
class NScripter
  FRAME_RATE = 60
  OVERLAY_Z = 10_000
  TEXT_Z = 20_000

  def initialize(_args)
    @dir = GAME_DIR
    @script = NScr::Script.load(@dir)
    RGSS::Graphics.resize_screen(@script.width, @script.height)
    RGSS::Graphics.frame_rate = FRAME_RATE
    RGSS.window_title = File.basename(@dir)
    RGSS::Font.default_path ||= RGSS.default_font_path
    archives = NScr::Archive.open_all(@dir)
    archives.each do |a|
      $stderr.puts "[NSCR-ARCHIVE] #{File.basename(a.path)}: #{a.entries.size} entries"
    end
    $stderr.puts "[NSCR-SCRIPT] lines=#{@script.lines.size} labels=#{@script.labels.size} " \
                 "screen=#{@script.width}x#{@script.height}"
    @interp = NScr::Interpreter.new(@script, @dir)
    assets = archives.empty? ? nil : NScr::Assets.new(archives)
    RGSS.asset_archive = assets
    @screen = Screen.new(@dir, assets, @script.width, @script.height, @interp.font_height)
    @auto = defined?(NSCR_AUTO_TEST) && NSCR_AUTO_TEST
    @frames = 0
    @wait = nil
    @wait_until = 0
    @choice = 0
    @mouse_was_down = false
    @done = false
  end

  def start
    loop do
      main_loop
      break if @done
    end
  rescue RGSS::Timeout
  end

  # One frame: the script acts on the previous frame's input state, then
  # Graphics flips the screen, as every other engine's main_loop does.
  def main_loop
    update unless @done
    RGSS::Input.update
    RGSS::Graphics.update
  end

  private

  def now_ms
    @frames * 1000 / FRAME_RATE
  end

  def update
    @frames += 1
    @interp.clock_ms = now_ms
    @screen.update
    down = RGSS::Input.mouse_pressed?
    clicked = down && !@mouse_was_down
    @mouse_was_down = down
    begin_wait if @wait.nil?
    case @wait[0]
    when :click
      answer if @auto || clicked || confirm? || skipping?
    when :delay
      answer if now_ms >= @wait_until || (@wait[2] && (@auto || clicked || confirm? || skipping?))
    when :effect
      answer unless @screen.fading?
    when :select
      update_select(clicked)
    when :end
      $stderr.puts "[NSCR-END]"
      @done = true
    else
      @wait = nil
    end
  end

  def confirm?
    RGSS::Input.trigger?(RGSS::Input::C)
  end

  # Holding Ctrl runs through every click wait, as in NScripter.
  def skipping?
    RGSS::Input.press?(RGSS::Input::CTRL)
  end

  def answer
    @interp.resume
    @wait = nil
  end

  def begin_wait
    @wait = @interp.run
    @interp.ops.each { |op| @screen.apply(op) }
    @interp.ops.clear
    case @wait[0]
    when :click
      text = @wait[1]
      $stderr.puts "[NSCR-TEXT] #{text.split("\n").join(' / ')}" unless text.empty?
    when :delay
      @wait_until = now_ms + @wait[1]
    when :select
      rows = @wait[1]
      $stderr.puts "[NSCR-SELECT] #{rows.map { |r| r[2] }.join(' | ')}"
      @choice = 0
      @screen.draw_choices(rows, @choice)
    end
  end

  def update_select(clicked)
    rows = @wait[1]
    picked = @auto
    index = @choice
    if RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.repeat?(RGSS::Input::UP)
      index = (index - 1) % rows.size
    elsif RGSS::Input.trigger?(RGSS::Input::DOWN) || RGSS::Input.repeat?(RGSS::Input::DOWN)
      index = (index + 1) % rows.size
    elsif confirm?
      picked = true
    else
      hover = @screen.choice_at(rows, RGSS::Input.mouse_x, RGSS::Input.mouse_y)
      unless hover.nil?
        index = hover
        picked = true if clicked
      end
    end
    if index != @choice
      @choice = index
      @screen.draw_choices(rows, @choice)
    end
    return unless picked
    $stderr.puts "[NSCR-PICK] #{@choice} #{rows[@choice][2]}"
    @interp.choose(@choice)
    @wait = nil
  end

  # The picture: background, three standing images, the text window and its
  # text, and the old screen held above them while an effect fades it out.
  class Screen
    SELECT_ON = "#ffffff"
    SELECT_OFF = "#a0a0a0"

    def initialize(dir, assets, width, height, font_height)
      @dir = dir
      @assets = assets
      @w = width
      @h = height
      @viewport = RGSS::Viewport.new(0, 0, width, height)
      @bg = RGSS::Sprite.new(@viewport)
      @bg.bitmap = RGSS::Bitmap.new(width, height)
      @bg.bitmap.fill_rect(0, 0, width, height, RGSS::Color.new(0, 0, 0, 255))
      @standing = {}
      @overlay = RGSS::Sprite.new(@viewport)
      @overlay.z = OVERLAY_Z
      @overlay.visible = false
      @holding = false
      @fade_left = 0
      @fade_total = 0
      @back = RGSS::Sprite.new(@viewport)
      @back.z = TEXT_Z
      @back.bitmap = RGSS::Bitmap.new(width, height)
      @text = RGSS::Sprite.new(@viewport)
      @text.z = TEXT_Z + 1
      @text.bitmap = RGSS::Bitmap.new(width, height)
      @font_h = font_height
      @bold = true
      @transmode = "leftup"
      @underline = height - 1
      draw_back("#999999", [0, 0, width - 1, height - 1])
      show_text(false)
    end

    def fading?
      @fade_left > 0
    end

    def update
      if @fade_left > 0
        @fade_left -= 1
        @overlay.opacity = 255 * @fade_left / @fade_total
        drop_overlay if @fade_left == 0
      end
      @viewport.update
    end

    def apply(op)
      case op[0]
      when :char
        show_text(true)
        draw_string(op[1], op[2], op[3], op[4])
      when :clear
        @text.bitmap.clear
      when :window
        @font_h = op[1]
        @bold = op[2]
        draw_back(op[4], op[5])
      when :texton
        show_text(true)
      when :textoff
        show_text(false)
      when :bg
        hold_screen
        set_background(op[1])
      when :ld
        hold_screen
        set_standing(op[1], op[2])
      when :cl
        hold_screen
        clear_standing(op[1])
      when :effect
        run_effect(op[1], op[2])
      when :bgm
        $stderr.puts "[NSCR-BGM] #{op[1]}"
        path = asset_path(op[1])
        op[2] ? RGSS::Audio.bgm_play(path) : RGSS::Audio.me_play(path)
      when :bgm_stop
        RGSS::Audio.bgm_stop
        RGSS::Audio.me_stop
      when :se
        path = asset_path(op[2])
        op[3] ? RGSS::Audio.bgs_play(path) : RGSS::Audio.se_play(path)
      when :se_stop
        RGSS::Audio.se_stop
        RGSS::Audio.bgs_stop
      when :caption
        RGSS.window_title = op[1]
      when :transmode
        @transmode = op[1]
      when :underline
        @underline = op[1]
      when :reset
        hold_screen
        set_background("#000000")
        drop_overlay
      end
    end

    def draw_choices(rows, selected)
      show_text(true)
      rows.each_with_index do |row, i|
        @text.bitmap.fill_rect(row[0], row[1], @w - row[0], @font_h + 4, RGSS::Color.new(0, 0, 0, 0))
        draw_string(row[0], row[1], row[2], i == selected ? SELECT_ON : SELECT_OFF)
      end
    end

    # The row under a point, or nil.
    def choice_at(rows, x, y)
      return nil if x.nil? || y.nil?
      rows.each_with_index do |row, i|
        return i if x >= row[0] && y >= row[1] && y < row[1] + @font_h + 4
      end
      nil
    end

    private

    def show_text(on)
      @back.visible = on
      @text.visible = on
    end

    def draw_string(x, y, text, color)
      font = @text.bitmap.font
      font.size = @font_h
      font.bold = @bold
      font.color = Screen.color(color)
      @text.bitmap.draw_text(x, y, @w - x, @font_h + 4, text)
    end

    def self.color(spec, alpha = 255)
      v = spec[1, 6].to_i(16)
      RGSS::Color.new((v >> 16) & 255, (v >> 8) & 255, v & 255, alpha)
    end

    # NScripter multiplies the picture by the window colour; a black veil of
    # the matching strength stands in for that.
    def draw_back(back, rect)
      b = @back.bitmap
      b.clear
      x1 = rect[0] || 0
      y1 = rect[1] || 0
      if back.start_with?("#")
        x2 = rect[2] || @w - 1
        y2 = rect[3] || @h - 1
        c = Screen.color(back)
        veil = 255 - (c.red + c.green + c.blue) / 3
        b.fill_rect(x1, y1, x2 - x1 + 1, y2 - y1 + 1, RGSS::Color.new(0, 0, 0, veil.to_i))
      else
        image = load_image(back, "copy", "setwindow")
        return if image.nil?
        b.blt(x1, y1, image, RGSS::Rect.new(0, 0, image.width, image.height))
        image.dispose
      end
    end

    # Keeps the screen as it is now above the changes that follow, until an
    # effect shows them. The text window goes with it, as NScripter's does.
    def hold_screen
      return if @holding
      show_text(false)
      snap = RGSS::Graphics.snap_to_bitmap
      return if snap.nil?
      @overlay.bitmap = snap
      @overlay.opacity = 255
      @overlay.visible = true
      @holding = true
    end

    def drop_overlay
      @fade_left = 0
      return unless @holding
      @holding = false
      @overlay.visible = false
      old = @overlay.bitmap
      @overlay.bitmap = nil
      old.dispose unless old.nil?
    end

    # Every effect but the instant one cross-fades over its duration.
    def run_effect(number, ms)
      frames = ms * FRAME_RATE / 1000
      if !@holding || number == 1 || frames < 1
        drop_overlay
      else
        @fade_total = frames
        @fade_left = frames
      end
    end

    def set_background(spec)
      clear_standing("a")
      b = @bg.bitmap
      if spec.start_with?("#")
        $stderr.puts "[NSCR-BG] #{spec}"
        b.fill_rect(0, 0, @w, @h, Screen.color(spec))
        return
      end
      image = load_image(spec, "copy", "bg")
      return if image.nil?
      $stderr.puts "[NSCR-BG] #{spec} #{image.width}x#{image.height}"
      b.fill_rect(0, 0, @w, @h, RGSS::Color.new(0, 0, 0, 255))
      b.blt((@w - image.width) / 2, (@h - image.height) / 2, image, RGSS::Rect.new(0, 0, image.width, image.height))
      image.dispose
    end

    def set_standing(pos, spec)
      clear_standing(pos)
      image = load_image(spec, nil, "ld #{pos}")
      return if image.nil?
      sprite = RGSS::Sprite.new(@viewport)
      sprite.bitmap = image
      centre = pos == "l" ? @w / 4 : (pos == "c" ? @w / 2 : @w * 3 / 4)
      sprite.x = centre - image.width / 2
      sprite.y = @underline + 1 - image.height
      sprite.z = pos == "c" ? 12 : (pos == "l" ? 11 : 10)
      @standing[pos] = sprite
      $stderr.puts "[NSCR-LD] #{pos} #{spec} #{image.width}x#{image.height} at #{sprite.x},#{sprite.y}"
    end

    def clear_standing(pos)
      names = pos == "a" ? @standing.keys : [pos]
      names.each do |name|
        sprite = @standing.delete(name)
        next if sprite.nil?
        image = sprite.bitmap
        sprite.dispose
        image.dispose unless image.nil?
      end
    end

    # The real path of an asset, or its name for the archives to answer.
    def asset_path(name)
      NScr.find_file(@dir, name) || name
    end

    # An image by its NScripter spec, `[:tag;]file`: the tag says where the
    # transparency comes from (`a` a mask in the right half, `l`/`r` the top
    # left/right pixel's colour, `c` none, `#rrggbb` that colour). mode
    # overrides it. nil, with a log line, when the file does not load.
    def load_image(spec, mode, what)
      file = spec
      tag = nil
      if spec.start_with?(":")
        semi = spec.index(";")
        unless semi.nil?
          tag = spec[1, semi - 1]
          file = spec[semi + 1, spec.size - semi - 1]
        end
      end
      cells = 1
      unless tag.nil?
        slash = tag.index("/")
        unless slash.nil?
          cells = tag[slash + 1, tag.size - slash - 1].to_i
          tag = tag[0, slash]
        end
      end
      cells = 1 if cells < 1
      mode = Screen.trans_mode(tag, @transmode, file) if mode.nil?
      pixels = bmp_pixels(file)
      if pixels.nil?
        image = RGSS::Bitmap.new(asset_path(file))
        return image if mode == "copy" && cells == 1
        pixels = [image.width, image.height, RGSS.bitmap_rgba(image)]
        image.dispose
      end
      Screen.cut_out(pixels[0], pixels[1], pixels[2], mode, cells)
    rescue RGSS::Bitmap::LoadError, NScr::Error => e
      $stderr.puts "[NSCR] #{what}: #{spec.inspect} failed to load: #{e.message}"
      nil
    end

    # [width, height, RGBA bytes] when the file, loose or archived, is a BMP.
    def bmp_pixels(file)
      path = NScr.find_file(@dir, file)
      bytes = if !path.nil?
                File.open(path, "rb") { |f| f.read }
              elsif !@assets.nil?
                @assets.read(file)
              end
      bytes.nil? || !NScr::Bmp.bmp?(bytes) ? nil : NScr::Bmp.decode(bytes)
    end

    def self.trans_mode(tag, default, file)
      if tag.nil? || tag.empty?
        return file.downcase.end_with?(".png") ? "copy" : default
      end
      return "alpha" if tag.start_with?("a")
      return "leftup" if tag.start_with?("l")
      return "rightup" if tag.start_with?("r")
      return "copy" if tag.start_with?("c")
      tag.start_with?("#") ? tag : "copy"
    end

    # A bitmap of the first of `cells` side-by-side cells of a picture `sw`
    # wide (R, G, B, A bytes in `src`), made transparent the way `mode` says.
    def self.cut_out(sw, h, src, mode, cells)
      cw = sw / cells
      w = mode == "alpha" ? cw / 2 : cw
      w = 1 if w < 1
      dst = "\0" * (w * h * 4)
      key = nil
      if mode == "leftup"
        key = [src.getbyte(0), src.getbyte(1), src.getbyte(2)]
      elsif mode == "rightup"
        at = (cw - 1) * 4
        key = [src.getbyte(at), src.getbyte(at + 1), src.getbyte(at + 2)]
      elsif mode.start_with?("#")
        c = color(mode)
        key = [c.red.to_i, c.green.to_i, c.blue.to_i]
      end
      y = 0
      while y < h
        s = y * sw * 4
        d = y * w * 4
        x = 0
        while x < w
          r = src.getbyte(s)
          g = src.getbyte(s + 1)
          b = src.getbyte(s + 2)
          a = src.getbyte(s + 3)
          if mode == "alpha"
            a = 255 - src.getbyte(s + w * 4)
          elsif !key.nil? && r == key[0] && g == key[1] && b == key[2]
            a = 0
          end
          dst.setbyte(d, r)
          dst.setbyte(d + 1, g)
          dst.setbyte(d + 2, b)
          dst.setbyte(d + 3, a)
          s += 4
          d += 4
          x += 1
        end
        y += 1
      end
      out = RGSS::Bitmap.new(w, h)
      RGSS.bitmap_set_rgba(out, dst)
      out
    end
  end
end

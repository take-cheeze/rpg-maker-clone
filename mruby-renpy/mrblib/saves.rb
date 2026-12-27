# The slots a game's own save and load screens use (renpy/loadsave.py): files
# save/<page>-<name>.rpysave next to the built-in picker's numbered ones, each
# with its time, name, JSON and a small picture.

module Renpy
  module Saves
    CALLS = %w[can_load load unlink_save copy_save rename_save list_slots list_saved_games newest_slot slot_mtime slot_json
               slot_screenshot _file_page _file_page_name _file_time _config _layout _menu_name _save_name _can_save].map { |n| "renpy.#{n}" }.freeze

    # config's values a game has not set.
    CONFIG = { "has_autosave" => true, "has_quicksave" => true, "quicksave_slots" => 10, "thumbnail_width" => 256,
               "thumbnail_height" => 144, "file_slotname_callback" => nil, "linear_saves_page_size" => nil,
               "has_sync" => false, "file_pages_per_folder" => 100 }.freeze

    # The file key of a slot name, nil for what cannot be one. The autosave
    # and the quick save are the built-in controls' own.
    def self.key(name)
      return name if name == AUTO_SLOT || name == QUICK_SLOT
      name = name.to_s
      return AUTO_SLOT if name == "auto-1"
      return QUICK_SLOT if name == "quick-1"
      name.match?(/\A[\w-]+\z/) ? name : nil
    end

    def self.exist?(dir, name)
      k = key(name)
      !dir.nil? && !k.nil? && File.exist?(Renpy.slot_path(dir, k))
    end

    # [slot name, seconds, JSON, picture file or nil] of a saved slot, nil
    # when there is none.
    def self.info(dir, name)
      return nil unless exist?(dir, name)
      out = [name.to_s, 0, {}, nil]
      File.open(Renpy.slot_path(dir, key(name)), "r") do |f|
        f.each_line do |l|
          k, v = l.chomp.split("=", 2)
          case k
          when "time" then out[1] = v.to_i
          when "json" then out[2] = Expr.load(v, {}, {})
          when "shot" then out[3] = v
          when "pc" then break
          end
        end
      end
      out
    end

    def self.names(dir)
      return [] if dir.nil? || !File.directory?("#{dir}/save")
      out = Dir.entries("#{dir}/save").select { |f| f.end_with?(".rpysave") }.map { |f| f[0...-8] }
      out = out.map { |n| n == AUTO_SLOT.to_s ? "auto-1" : n == QUICK_SLOT.to_s ? "quick-1" : n }
      out.reject { |n| n.match?(/\A\d+\z/) }.sort
    end

    def self.matching(dir, regexp)
      re = regexp.nil? ? nil : Regexp.new("\\A(?:#{regexp})")
      names(dir).select { |n| re.nil? || n.match?(re) }
    end

    def self.delete(dir, name)
      i = info(dir, name)
      return if i.nil?
      drop_picture(dir, i)
      File.delete(Renpy.slot_path(dir, key(name)))
      $stderr.puts "[RENPY-SAVE] deleted #{name}"
    end

    def self.drop_picture(dir, info)
      return if info.nil? || info[3].nil?
      path = "#{dir}/save/#{info[3]}"
      File.delete(path) if File.exist?(path)
    end

    def self.copy(dir, from, to)
      return if from == to || !exist?(dir, from) || key(to).nil?
      delete(dir, to)
      text = File.open(Renpy.slot_path(dir, key(from)), "r") { |f| f.read }
      shot = info(dir, from)[3]
      unless shot.nil?
        bytes = File.open("#{dir}/save/#{shot}", "rb") { |f| f.read }
        text = text.sub("shot=#{shot}\n", "shot=#{to}.#{shot.split('.', 2)[1]}\n")
        File.open("#{dir}/save/#{to}.#{shot.split('.', 2)[1]}", "wb") { |f| f.write(bytes) }
      end
      File.open(Renpy.slot_path(dir, key(to)), "w") { |f| f.write(text) }
    end

    # A 24-bit BMP of a Bitmap.
    def self.bmp(bitmap)
      w = bitmap.width
      h = bitmap.height
      pad = [0] * (-(w * 3) % 4)
      size = (w * 3 + pad.size) * h
      out = "BM" + [54 + size, 0, 54, 40, w, h, 1, 24, 0, size, 2835, 2835, 0, 0].pack("VVVVVVvvVVVVVV")
      (0...h).each do |i|
        row = []
        w.times do |x|
          c = bitmap.get_pixel(x, h - 1 - i)
          row.push(c.blue.to_i, c.green.to_i, c.red.to_i)
        end
        out << (row + pad).pack("C*")
      end
      out
    end

    def self.config(name)
      store = PyRef.store || {}
      store.key?("config.#{name}") ? store["config.#{name}"] : CONFIG[name]
    end

    def self.call(name, args, kw, project)
      return config(args[0]) if name == "_config"
      dir = project.nil? ? nil : project.dir
      store = PyRef.store || {}
      case name
      when "can_load" then exist?(dir, args[0])
      when "load"
        raise ExprError, "renpy.load(#{Expr.repr(args[0])}): no such save" unless exist?(dir, args[0])
        raise ScreenLeave.new(:load, key(args[0]))
      when "unlink_save" then delete(dir, args[0].to_s)
      when "copy_save" then copy(dir, args[0].to_s, args[1].to_s)
      when "rename_save"
        copy(dir, args[0].to_s, args[1].to_s)
        delete(dir, args[0].to_s) unless args[0] == args[1]
      when "list_slots" then matching(dir, args[0] || kw["regexp"])
      when "list_saved_games"
        found = matching(dir, args[0] || kw["regexp"])
        return found if Expr.truthy?(args.size > 1 ? args[1] : kw["fast"])
        found.map do |n|
          i = info(dir, n)
          [n, i[2]["_save_name"] || "", picture(i), i[1].to_f]
        end
      when "newest_slot"
        found = matching(dir, args[0] || kw["regexp"]).map { |n| info(dir, n) }
        found.empty? ? nil : found.max_by { |i| i[1] }[0]
      when "slot_mtime"
        i = info(dir, args[0])
        i.nil? ? nil : i[1].to_f
      when "slot_json"
        i = info(dir, args[0])
        i.nil? ? nil : i[2]
      when "slot_screenshot"
        i = info(dir, args[0])
        i.nil? ? nil : picture(i)
      when "_file_page"
        unless args.empty?
          store["persistent._file_page"] = args[0]
          Renpy.save_persistent(dir, store) unless dir.nil?
        end
        store["persistent._file_page"] || "1"
      when "_file_page_name"
        all = store["persistent._file_page_name"]
        all = store["persistent._file_page_name"] = {} unless all.is_a?(Hash)
        return all[args[0]] if args.size < 2
        args[1].nil? ? all.delete(args[0]) : all[args[0]] = args[1]
        Renpy.save_persistent(dir, store)
        nil
      when "_file_time" then PyLib.strftime(PyLib.local_time(args[1]), Renpy.translate_string(args[0]).sub(/\A\{#[^}]*\}/, ""))
      when "_layout" then Expr.lookup("layout.#{args[0]}", store)
      when "_menu_name" then PyLib.menu_name
      when "_save_name" then store["save_name"] || ""
      when "_can_save" then !PyLib.scene.nil? && (!store.key?("config.save") || Expr.truthy?(store["config.save"]))
      end
    end

    def self.picture(info)
      info[3].nil? ? nil : PyLib.disp("Image", { image: "../save/#{info[3]}" })
    end
  end
end

class RenpyVN
  class PlayScene
    private

    # Keeps the picture of the game for the next save: a menu over it is not
    # to be in it.
    def take_screenshot
      @shot.dispose unless @shot.nil?
      @shot = RGSS::Graphics.snap_to_bitmap
    end

    # The lines of a named slot (Renpy::Saves.info), its picture written.
    def slot_lines(slot, extra)
      now = Time.now.to_i
      json = { "_save_name" => extra.nil? ? @store["save_name"].to_s : extra.to_s,
               "_renpy_version" => Renpy::PyLib::RENPY_VERSION.dup, "_version" => @store["config.version"].to_s, "_ctime" => now }
      calls = @store["config.save_json_callbacks"]
      calls.each { |f| Renpy::Python.call_value(f, [json], [], @store) } if calls.is_a?(Array)
      out = ["time=#{now}", "json=#{Renpy::Expr.dump(json)}"]
      out.push("shot=#{write_shot(slot, now)}") unless slot == Renpy::AUTO_SLOT || (@shot.nil? && take_screenshot.nil?)
      out
    end

    # The file is named by its time, so no cache shows the one before it.
    def write_shot(slot, now)
      small = RGSS::Bitmap.new(Renpy::Saves.config("thumbnail_width"), Renpy::Saves.config("thumbnail_height"))
      small.stretch_blt(RGSS::Rect.new(0, 0, small.width, small.height), @shot, RGSS::Rect.new(0, 0, @shot.width, @shot.height))
      name = "#{slot}.#{now}.bmp"
      Renpy::Saves.drop_picture(@project.dir, Renpy::Saves.info(@project.dir, slot))
      File.open("#{@project.dir}/#{SAVE_DIR}/#{name}", "wb") { |f| f.write(Renpy::Saves.bmp(small)) }
      small.dispose
      name
    end
  end
end

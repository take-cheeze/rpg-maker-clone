# encoding: UTF-8
#
# RGSS stand-ins that draw and sound nothing, so mruby-renpy's runtime runs
# headless under CRuby. Shared by the scripts/renpy harnesses that drive
# RenpyVN / PlayScene a frame at a time.

module RGSS
  # Whether a sprite's ox/oy move its x/y (RenpyVN turns it off).
  def self._ignore_sprite_origin(*_args); end

  class Stub
    def initialize(*_args); end

    def method_missing(name, *_args)
      %i[width height size].include?(name) ? 0 : self
    end

    def disposed?
      false
    end

    def respond_to_missing?(*_args)
      true
    end
  end
  class Viewport < Stub; end
  class Sprite < Stub
    attr_accessor :x, :y, :z, :bitmap
    attr_writer :zoom_x, :zoom_y

    def zoom_x
      @zoom_x || 1.0
    end

    def zoom_y
      @zoom_y || 1.0
    end
  end
  class Window < Stub; end
  class Bitmap < Stub; end
  class Rect < Stub; end
  class Color < Stub; end
  class Tone < Stub; end
  class Timeout < StandardError; end
  class Font < Stub
    class << self
      attr_accessor :default_path
    end

    def self.default_size
      22
    end
  end
  # Any other call (update, resize_screen, ...) is a no-op.
  module Graphics
    def self.width
      1280
    end

    def self.height
      720
    end

    def self.snap_to_bitmap
      Bitmap.new
    end

    def self.method_missing(*_args); end

    def self.respond_to_missing?(*_args)
      true
    end
  end
  # Positions (bgm_pos, ...) read as 0; every play/stop/fade is a no-op.
  # No video decoder: RGSS.video_open answers nil, as in a build without one.
  def self.video_open(_path)
    nil
  end

  module Audio
    def self.method_missing(name, *_args)
      name.to_s.end_with?("_pos") ? 0 : nil
    end

    def self.respond_to_missing?(*_args)
      true
    end
  end
  # One key held per frame: `key` is what trigger?/press? report.
  module Input
    UP = 8
    DOWN = 2
    B = 12
    C = 13
    L = 20
    R = 21
    A = 22
    CTRL = 23
    LEFT = 4
    RIGHT = 6
    SHIFT = 16
    HOME = 30
    END_KEY = 31
    DELETE = 32
    @mouse_x = 0
    @mouse_y = 0
    @text = ""
    @scroll_y = 0
    @text_host = false
    class << self
      attr_accessor :key, :mouse_x, :mouse_y, :mouse_down, :text, :scroll_y
      attr_writer :text_host
    end

    def self.text_host?
      @text_host
    end

    def self.mouse_pressed?
      @mouse_down == true
    end

    def self.trigger?(k)
      @key == k
    end

    def self.press?(k)
      @key == k
    end

    def self.repeat?(_k)
      false
    end

    def self.update; end

    def self._push(*_args); end
  end

  class << self
    attr_accessor :window_title
  end

  def self.default_font_path
    ""
  end

  def self.zlib_inflate(s)
    require 'zlib'
    Zlib::Inflate.inflate(s)
  end
end

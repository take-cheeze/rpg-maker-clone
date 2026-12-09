#!/usr/bin/env ruby
# frozen_string_literal: true

# Decode a Maix Amigo Renode LCD capture ($MAIX_SPI_LOG: `D <dc> <hex32> <frame_bytes>` lines from app/maix/renode's
# DMA hook + GPIO pairing) into a framebuffer.
#
# The driver's traffic is plain ST7789 in the driver's own coordinate space: `2A` (CASET: 4 param bytes xs_hi xs_lo
# xe_hi xe_lo), `2B` (RASET, same for rows), `2C` (RAMWR: one RGB565 pixel per 16 bits), everything else ignored.
# Command params arrive one byte per bus unit (low 8 bits); pixels arrive `frame_bytes / 2` per unit -- two per 32-bit
# SPI frame (drawImage()) or one per 16-bit frame (maix_display.cxx's tft_write_half(), whose DMA unit is zero-padded
# to 32 bits, so the count comes from the SPI frame-size register, not the DMA width -- see the hook). `frame_bytes`
# defaults to 4 (the older capture format) when a line omits it. Stdlib only, so CI needs nothing installed.
#
# Usage:
#   scripts/maix/lcd_decode.rb capture.log frame.ppm [--expect-color 001f]
#       [--min-fraction 0.45] [--min-colors 3] [--expect-size 320x240]
# Prints a `MAIX-LCD ...` stats line and exits nonzero when an expectation fails -- the line is what CI greps, the
# exit code is what gates it.

FB_W = 320
FB_H = 480

def rgb565_to_rgb888(px)
  r = (px >> 11) & 0x1F
  g = (px >> 5) & 0x3F
  b = px & 0x1F
  [(r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2)]
end

# Replays the ST7789 command stream onto a FB_W x FB_H RGB565 framebuffer.
class Decoder
  attr_reader :fb, :max_x, :max_y, :n_pixels

  def initialize
    @fb = Array.new(FB_W * FB_H, 0)
    @max_x = @max_y = 0
    @cmd = nil
    @params = []
    @win = [0, 0, 0, 0]
    @px = []
    @n_pixels = 0
  end

  def feed(dc, word, frame_bytes)
    if dc.zero?
      flush_pixels
      @px = []
      set_window if [0x2A, 0x2B].include?(@cmd) && @params.size == 4
      @cmd = word & 0xFF
      @params = []
    elsif @cmd == 0x2C
      [1, frame_bytes / 2].max.times { |k| @px << ((word >> (16 * k)) & 0xFFFF) }
    elsif [0x2A, 0x2B].include?(@cmd)
      @params << (word & 0xFF)
    end
  end

  # A RAMWR shorter than its window stops where the data does and is not counted in n_pixels.
  def flush_pixels
    xs, ys, xe, ye = @win
    k = 0
    (ys..ye).each do |y|
      (xs..xe).each do |x|
        return if k >= @px.size

        @fb[(y * FB_W) + x] = @px[k] if x >= 0 && x < FB_W && y >= 0 && y < FB_H
        k += 1
      end
    end
    @n_pixels += k
  end

  private

  def set_window
    a = (@params[0] << 8) | @params[1]
    b = (@params[2] << 8) | @params[3]
    if @cmd == 0x2A
      @win[0] = a
      @win[2] = b
    else
      @win[1] = a
      @win[3] = b
    end
    @max_x = [@max_x, @win[2]].max
    @max_y = [@max_y, @win[3]].max
  end
end

def usage_error(message)
  warn message
  exit 2
end

def main(args)
  if args.size < 2
    usage_error('usage: lcd_decode.rb capture.log frame.ppm [--expect-color 001f] [--min-fraction F] ' \
                '[--min-colors N] [--expect-size WxH]')
  end
  cap_path, ppm_path = args
  expect_color = 0x001F
  min_fraction = 0.0
  min_colors = 0
  expect_size = nil
  args[2..].each_slice(2) do |opt, value|
    case opt
    when '--expect-color' then expect_color = Integer(value, 16)
    when '--min-fraction' then min_fraction = Float(value)
    when '--min-colors' then min_colors = Integer(value, 10)
    when '--expect-size' then expect_size = value.split('x').map { |v| Integer(v, 10) }
    else usage_error("unknown arg: #{opt}")
    end
  end

  dec = Decoder.new
  File.foreach(cap_path) do |line|
    parts = line.split
    next unless [3, 4].include?(parts.size) && parts[0] == 'D'

    dec.feed(Integer(parts[1], 10), Integer(parts[2], 16), parts.size == 4 ? Integer(parts[3], 10) : 4)
  end
  dec.flush_pixels

  colors = dec.fb.tally
  match = colors.fetch(expect_color, 0).fdiv(FB_W * FB_H)

  File.binwrite(ppm_path, "P6\n#{FB_W} #{FB_H}\n255\n".b + dec.fb.flat_map { |p| rgb565_to_rgb888(p) }.pack('C*'))

  extent = [dec.max_x + 1, dec.max_y + 1]
  reasons = []
  reasons << format('color %04x %.3f < %.3f', expect_color, match, min_fraction) if match < min_fraction
  reasons << format('colors %d < %d', colors.size, min_colors) if colors.size < min_colors
  reasons << format('extent %dx%d != %dx%d', *extent, *expect_size) if expect_size && extent != expect_size
  puts format('MAIX-LCD pixels=%d match=%.3f distinct=%d extent=%dx%d %s', dec.n_pixels, match, colors.size, *extent,
              reasons.empty? ? 'OK' : "FAIL #{reasons.join('; ')}")
  reasons.empty? ? 0 : 1
end

exit main(ARGV)

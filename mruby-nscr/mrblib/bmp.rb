# A decoder for the uncompressed Windows bitmaps NScripter games are made of.
# The engine's image loader (stb_image) refuses 24-bit BMPs read from memory.
module NScr
  module Bmp
    def self.bmp?(bytes)
      bytes.bytesize >= 54 && bytes.getbyte(0) == 0x42 && bytes.getbyte(1) == 0x4d
    end

    def self.le16(s, i)
      s.getbyte(i) | (s.getbyte(i + 1) << 8)
    end

    # Sizes and offsets of a readable file fit in 31 bits; the top byte's sign
    # bit only marks a top-down height.
    def self.le32(s, i)
      v = s.getbyte(i) | (s.getbyte(i + 1) << 8) | (s.getbyte(i + 2) << 16)
      top = s.getbyte(i + 3)
      top >= 0x80 ? v + ((top - 0x100) * 0x100_0000) : v + (top << 24)
    end

    # [width, height, pixels] of an 8, 24 or 32 bit uncompressed BMP; pixels
    # are R, G, B, A bytes, top row first, all opaque.
    def self.decode(bytes)
      raise Error, "not a BMP" unless bmp?(bytes)
      offset = le32(bytes, 10)
      header = le32(bytes, 14)
      raise Error, "BMP header of #{header} bytes" if header < 40
      w = le32(bytes, 18)
      h = le32(bytes, 22)
      bpp = le16(bytes, 28)
      compression = le32(bytes, 30)
      top_down = h < 0
      h = -h if top_down
      raise Error, "BMP of #{w}x#{h}" if w <= 0 || h <= 0
      raise Error, "BMP compression #{compression}" unless compression == 0 || (compression == 3 && bpp == 32)
      raise Error, "BMP of #{bpp} bits" unless bpp == 8 || bpp == 24 || bpp == 32
      step = bpp / 8
      row = (w * step + 3) / 4 * 4
      raise Error, "BMP: truncated" if offset < 14 + header || offset + row * h > bytes.bytesize
      palette = 14 + header
      out = "\0" * (w * h * 4)
      y = 0
      while y < h
        s = offset + row * (top_down ? y : h - 1 - y)
        d = y * w * 4
        x = 0
        while x < w
          if bpp == 8
            c = palette + bytes.getbyte(s) * 4
            raise Error, "BMP: colour outside the palette" if c + 3 > offset
            out.setbyte(d, bytes.getbyte(c + 2))
            out.setbyte(d + 1, bytes.getbyte(c + 1))
            out.setbyte(d + 2, bytes.getbyte(c))
          else
            out.setbyte(d, bytes.getbyte(s + 2))
            out.setbyte(d + 1, bytes.getbyte(s + 1))
            out.setbyte(d + 2, bytes.getbyte(s))
          end
          out.setbyte(d + 3, 255)
          s += step
          d += 4
          x += 1
        end
        y += 1
      end
      [w, h, out]
    end
  end
end

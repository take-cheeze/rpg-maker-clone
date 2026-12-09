# frozen_string_literal: true

# Shared writers for the authored MV/MZ test beds (scripts/gen/mv-sample.rb, mz-sample.rb): JSON in the editor's
# compact form, and hand-encoded PNG/WAV so no image or audio library is needed.
require 'fileutils'
require 'json'
require 'zlib'

class SampleWriter
  def initialize(root)
    @root = root
  end

  def write_json(name, obj)
    path = File.join(@root, 'data', name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "#{JSON.generate(obj)}\n")
  end

  # An 8-bit RGBA PNG; `pixels` is a binary String of w*h*4 bytes.
  def write_png(rel_path, width, height, pixels)
    stride = width * 4
    raw = String.new(capacity: (stride + 1) * height, encoding: Encoding::BINARY)
    height.times do |y|
      raw << "\0" << pixels.byteslice(y * stride, stride) # filter type 0 (none)
    end
    png = "\x89PNG\r\n\x1a\n".b
    png << chunk('IHDR', [width, height, 8, 6, 0, 0, 0].pack('NNC5'))
    png << chunk('IDAT', Zlib::Deflate.deflate(raw, 9))
    png << chunk('IEND', '')
    write_file(rel_path, png)
  end

  # A short 16-bit mono PCM sine beep with a 64-sample linear fade in/out. The math matches IEEE double evaluation
  # order step by step so the bytes are reproducible.
  def write_wav(rel_path, freq: 440, ms: 120, rate: 8000, vol: 0.4)
    n = (rate * ms / 1000.0).to_i
    samples = Array.new(n) do |i|
      env = [1.0, i / 64.0, (n - i) / 64.0].min
      (vol * env * 32_767 * Math.sin(2 * Math::PI * freq * i / rate)).to_i
    end
    data = samples.pack('s<*')
    fmt = [1, 1, rate, rate * 2, 2, 16].pack('v2V2v2') # PCM mono 16-bit
    body = "WAVEfmt #{[fmt.bytesize].pack('V')}".b + fmt + "data#{[data.bytesize].pack('V')}".b + data
    write_file(rel_path, "RIFF#{[body.bytesize].pack('V')}".b + body)
  end

  private

  def chunk(type, data)
    typed = type.b + data.b
    [data.bytesize].pack('N') + typed + [Zlib.crc32(typed)].pack('N')
  end

  def write_file(rel_path, bytes)
    path = File.join(@root, rel_path)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, bytes)
  end
end

# A tiny RGBA pixel buffer with the few primitives the beds' art needs.
class Canvas
  attr_reader :w, :h, :px

  def initialize(width, height)
    @w = width
    @h = height
    @px = "\0".b * (width * height * 4) # transparent
  end

  def set(x, y, c)
    return unless x >= 0 && x < @w && y >= 0 && y < @h

    i = (y * @w + x) * 4
    @px.setbyte(i, c[0])
    @px.setbyte(i + 1, c[1])
    @px.setbyte(i + 2, c[2])
    @px.setbyte(i + 3, c.size > 3 ? c[3] : 255)
  end

  def fill(x0, y0, width, height, c)
    (y0...(y0 + height)).each do |y|
      (x0...(x0 + width)).each { |x| set(x, y, c) }
    end
  end

  def frame(x0, y0, width, height, c, thickness = 1)
    thickness.times do |t|
      fill(x0 + t, y0 + t, width - 2 * t, 1, c)
      fill(x0 + t, y0 + height - 1 - t, width - 2 * t, 1, c)
      fill(x0 + t, y0 + t, 1, height - 2 * t, c)
      fill(x0 + width - 1 - t, y0 + t, 1, height - 2 * t, c)
    end
  end
end

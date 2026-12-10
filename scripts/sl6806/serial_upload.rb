#!/usr/bin/env ruby
# frozen_string_literal: true

USAGE = <<~TEXT
  Uploads the SL6806 game firmware over the running game's USB serial port: no power cycle.

      scripts/sl6806/serial_upload.rb [APP_BUILD_DIR, default ./build-sl6806/app] [--log SECONDS]
      scripts/sl6806/serial_upload.rb --put FILE [NAME]      a new file in /rpg2k on the TF card
      scripts/sl6806/serial_upload.rb --get NAME [OUT]       a file from /rpg2k on the TF card (a save, say)
      scripts/sl6806/serial_upload.rb --reg [ADDR | ADDR=VALUE | hz] ...   peripheral registers, in order
      scripts/sl6806/serial_upload.rb --screen OUT.ppm       the screen as the game draws it now
      scripts/sl6806/serial_upload.rb --tree                 the compositor's nodes, back to front
      scripts/sl6806/serial_upload.rb --keys KEY ...         button presses, in order: up down left right c (decide)
                                                             b (cancel) a, each 4 frames then 4 released; KEY*N holds
                                                             it N frames, a+b presses both, wait:N waits N frames
      scripts/sl6806/serial_upload.rb --ivars [PATH] ...     the game object's instance variables, or those of the
                                                             object at PATH ("@scenes[-1].@state.@screen")

  The game (app/sl6806/src/sl6806_update.cxx) takes the payload, then only the 4 KiB sectors of xip.bin + game.bin that
  differ are erased, written and read back, and it restarts into the new firmware. --log copies the new firmware's log
  to stdout for that long. The first install still goes through scripts/sl6806/upload.bash in bootloader mode.

  --put writes FILE into the card's game folder as NAME (default its own name), then the game carries on: a new file only,
  never over one that is there (a taken name is refused).

  --reg reads (ADDR) or stores (ADDR=VALUE) 32-bit peripheral registers, hex, and "hz" measures the core clock against
  USB's 1 ms frames; then the game carries on.
TEXT

require 'zlib'
require_relative '../serial/tty_port'

BASE = 0x10000
LIMIT = 0x3F9000
SECTOR = 0x1000
CHUNK = 0x1000
STATUS = { 1 => 'address out of range', 2 => 'CRC mismatch', 3 => 'read back differs', 4 => 'no payload',
           5 => 'timed out', 6 => 'unknown ROM flash driver', 7 => 'the flash is already half-written',
           8 => 'the card failed or is full (see the [SL6806] log)', 9 => 'that name is taken' }.freeze

def now
  Process.clock_gettime(Process::CLOCK_MONOTONIC)
end

# SL6806_PORT names the port outright (serial_upload_check.rb points it at a pty).
def find_port(wait)
  return ENV['SL6806_PORT'] if ENV['SL6806_PORT']

  deadline = now + wait
  loop do
    Dir.glob('/sys/class/tty/ttyACM*').each do |tty_dir|
      usb = File.realpath(File.join(tty_dir, 'device', '..'))
      ids = %w[idVendor idProduct].map { |f| File.read(File.join(usb, f)).strip }
      return "/dev/#{File.basename(tty_dir)}" if ids == %w[1209 0001]
    rescue SystemCallError
      next
    end
    if now > deadline
      abort 'error: no SL6806 serial port (1209:0001); is the game running? ' \
            'The first install needs scripts/sl6806/upload.bash'
    end
    sleep 0.2
  end
end

# The device side of the protocol: every frame is a command letter plus little-endian fields, and every command is
# answered with one status byte (0 = done).
class Player
  def initialize(path)
    @port = TtyPort.new(path)
    @port.ioflush
  end

  def close = @port.close
  def write(bytes) = @port.write(bytes)

  def read(size, timeout)
    @port.read_exact(size, timeout) or abort 'error: the player stopped answering'
  end

  def until(marker, timeout)
    @port.skip_past(marker, timeout) or abort "error: no #{marker.inspect} from the player"
  end

  def status(what, timeout = 10)
    s = read(1, timeout).ord
    abort "error: #{what}: #{STATUS.fetch(s) { "status #{s}" }}" unless s.zero?
  end

  def read_some(wait) = @port.read_some(4096, wait)

  def start_update
    write("\nsl6806-update\n".b)
    self.until("UPDATE READY\n".b, 60)
  end
end

def framed(letter, header, data = nil)
  out = letter.b + header
  out << data << [Zlib.crc32(data)].pack('V') if data
  out
end

def put(path, name)
  data = File.binread(path)
  raw = name.b
  port = Player.new(find_port(5))
  port.start_update
  start = now
  port.write("F#{[data.bytesize, raw.bytesize].pack('Vv')}".b + raw)
  port.status("creating #{name}", 60)
  done = 0
  (0...data.bytesize).step(CHUNK) do |off|
    chunk = data.byteslice(off, CHUNK)
    port.write(framed('D', [chunk.bytesize].pack('V'), chunk))
    port.status("writing at #{off}", 30)
    done += chunk.bytesize
    next unless done % (1 << 20) < CHUNK || done == data.bytesize

    t = now - start
    print format("\r%d of %d KiB, %.0f KiB/s", done / 1024, data.bytesize / 1024, done / 1024.0 / [t, 1e-3].max)
    $stdout.flush
  end
  port.write('K')
  port.status('committing', 60)
  port.write("V#{[raw.bytesize].pack('v')}".b + raw)
  port.status("reading #{name} back", 600)
  crc = port.read(4, 10).unpack1('V')
  want = Zlib.crc32(data)
  abort format('error: /rpg2k/%s reads back with CRC %08x, want %08x', name, crc, want) unless crc == want
  port.write('X')
  port.status('resuming')
  puts format("\n/rpg2k/%s written and read back in %.1f s", name, now - start)
end

def reg(items)
  port = Player.new(find_port(5))
  port.start_update
  items.each do |item|
    if item == 'hz'
      port.write('H')
      port.status('measuring', 30)
      puts "core clock: #{port.read(4, 10).unpack1('V')} Hz"
    elsif item.include?('=')
      addr, value = item.split('=', 2).map { |x| Integer(x, 16) }
      port.write("S#{[addr, value].pack('VV')}".b)
      port.status(format('storing 0x%08x', addr))
      puts format('0x%08x <- 0x%08x', addr, value)
    else
      addr = Integer(item, 16)
      port.write("M#{[addr].pack('V')}".b)
      port.status(format('reading 0x%08x', addr))
      puts format('0x%08x = 0x%08x', addr, port.read(4, 10).unpack1('V'))
    end
  end
  port.write('X')
  port.status('resuming')
end

def get(name, out)
  raw = name.b
  port = Player.new(find_port(5))
  port.start_update
  port.write("G#{[raw.bytesize].pack('v')}".b + raw)
  port.status("opening #{name}", 60)
  size = port.read(4, 10).unpack1('V')
  data = size.positive? ? port.read(size, 60 + (size / 50_000)) : ''.b
  port.status("reading #{name}", 60)
  crc = port.read(4, 10).unpack1('V')
  port.write('X')
  port.status('resuming')
  got = Zlib.crc32(data)
  abort format("error: %s arrived with CRC %08x, the card's is %08x", name, got, crc) unless crc == got
  File.binwrite(out, data)
  puts "#{out}: #{size} bytes"
end

# The rectangles are in the game's 320x240 coordinates, before the panel narrows them.
def screen(out)
  port = Player.new(find_port(5))
  port.start_update
  port.write('Q')
  port.status('capturing', 10)
  width = 320
  height = 240
  rgb = "\0".b * (width * height * 3)
  loop do
    x, y, w, h = port.read(8, 30).unpack('v4')
    break if w.zero?

    px = port.read(w * h * 2, 30).unpack('v*')
    h.times do |r|
      w.times do |c|
        v = px[(r * w) + c]
        o = (((y + r) * width) + x + c) * 3
        rgb.setbyte(o, ((v >> 11) & 31) * 255 / 31)
        rgb.setbyte(o + 1, ((v >> 5) & 63) * 255 / 63)
        rgb.setbyte(o + 2, (v & 31) * 255 / 31)
      end
    end
  end
  port.status('capturing', 10)
  port.write('X')
  port.status('resuming')
  File.binwrite(out, "P6\n#{width} #{height}\n255\n".b + rgb)
  puts "#{out}: #{width}x#{height}"
end

# A request answered by status, text up to a NUL, status.
def text_reply(port, frame, what)
  port.write(frame)
  port.status(what, 10)
  text = +''.b
  text << port.read(1, 10) until text.end_with?("\0")
  port.status(what, 10)
  text.chomp("\0").force_encoding('UTF-8').scrub
end

def tree
  port = Player.new(find_port(5))
  port.start_update
  puts text_reply(port, 'N', 'listing')
  port.write('X')
  port.status('resuming')
end

# The firmware keeps symbols as ids only: names go out as ids and come back as names, through the libmruby's
# presym table (SL6806_PRESYM, default the build-sl6806 one).
def presym
  path = ENV.fetch('SL6806_PRESYM', File.join(__dir__, '../../build-sl6806/wio/include/mruby/presym/id.h'))
  ids = {}
  File.foreach(path) do |l|
    m = l.match(/MRB_(IV|CV|G)?SYM(?:_[QEB])?__(\w+) = (\d+),/) or next
    prefix = { 'IV' => '@', 'CV' => '@@', 'G' => '$' }.fetch(m[1], '')
    ids[m[3].to_i] = "#{prefix}#{m[2]}"
  end
  ids
end

def ivars(paths)
  names = presym
  ids = names.invert
  port = Player.new(find_port(5))
  port.start_update
  (paths.empty? ? [''] : paths).each do |path|
    puts "== #{path.empty? ? 'the game' : path}"
    wire = path.gsub(/@\w+/) { |n| "##{ids.fetch(n) { abort "error: no symbol #{n} in the presym table" }}" }
    text = text_reply(port, "I#{[wire.bytesize].pack('v')}".b + wire.b, "reading #{path}")
    puts text.gsub(/(@?)[sS]__(\d+)/) { names.fetch(Regexp.last_match(2).to_i) { Regexp.last_match(0) } }
  end
  port.write('X')
  port.status('resuming')
end

KEY_BITS = { 'up' => 0, 'down' => 1, 'left' => 2, 'right' => 3, 'a' => 4, 'b' => 5, 'c' => 6 }.freeze

# Each KEY becomes a press and a release (REMOTE_KEYS): [bits, frames] pairs.
def key_entries(words)
  words.flat_map do |w|
    if (m = w.match(/\Await:(\d+)\z/))
      next [[0, Integer(m[1])]]
    end

    names, frames = w.split('*', 2)
    bits = names.split('+').sum do |n|
      1 << KEY_BITS.fetch(n.downcase) { abort "error: no key #{n} (#{KEY_BITS.keys.join(' ')})" }
    end
    [[bits, frames ? Integer(frames) : 4], [0, 4]]
  end
end

def keys(words)
  entries = key_entries(words)
  abort 'error: at most 32 presses and waits at a time (16 keys)' if entries.size > 32
  port = Player.new(find_port(5))
  port.start_update
  port.write("Y#{[entries.size].pack('v')}".b + entries.map { |bits, n| [bits, n].pack('Q<v') }.join)
  port.status('queueing the keys')
  port.write('X')
  port.status('resuming')
  puts "#{entries.sum { |_, n| n }} frames of keys queued"
end

def pad(bytes)
  bytes + ("\0".b * (-bytes.bytesize % SECTOR))
end

def upload(app, log)
  payload, xip, game = %w[payload.bin xip.bin game.bin].map { |f| File.binread(File.join(app, f)) }
  region = pad(pad(xip) + game) # the layout scripts/sl6806/upload.bash writes
  if region.bytesize > LIMIT - BASE
    abort format('error: %d bytes is over the %d the flash has', region.bytesize, LIMIT - BASE)
  end

  start = now
  port = Player.new(find_port(5))
  port.start_update

  port.write(framed('P', [payload.bytesize].pack('V'), payload))
  port.status('payload')

  sectors = region.bytesize / SECTOR
  sectors.times { |i| port.write("C#{[BASE + (i * SECTOR), SECTOR].pack('VV')}".b) }
  differ = Array.new(sectors) do |i|
    port.status(format('reading flash 0x%x', BASE + (i * SECTOR)))
    port.read(4, 10).unpack1('V') != Zlib.crc32(region.byteslice(i * SECTOR, SECTOR))
  end
  compared = now

  written = 0
  i = 0
  while i < sectors
    unless differ[i]
      i += 1
      next
    end
    j = i
    j += 1 while j < sectors && differ[j]
    addr = BASE + (i * SECTOR)
    size = (j - i) * SECTOR
    port.write("E#{[addr, size].pack('VV')}".b)
    port.status(format('erasing 0x%x..0x%x', addr, addr + size), 60)
    (0...size).step(CHUNK) do |off|
      data = region.byteslice((i * SECTOR) + off, CHUNK)
      port.write(framed('W', [addr + off, data.bytesize].pack('VV'), data))
      port.status(format('writing 0x%x', addr + off))
    end
    written += size
    puts format('flash 0x%x..0x%x written and verified', addr, addr + size)
    i = j
  end

  port.write('R')
  port.status('restart')
  port.close
  puts format('%d of %d KiB rewritten: compared in %.1f s, done in %.1f s; restarting',
              written / 1024, region.bytesize / 1024, compared - start, now - start)
  return unless log.positive?

  sleep 0.5 # the old port goes away first
  port = Player.new(find_port(15))
  deadline = now + log
  while (left = deadline - now).positive?
    chunk = port.read_some(left) or next
    $stdout.binmode.write(chunk)
    $stdout.flush
  end
end

args = ARGV.dup
case args.first
when '--get'
  abort USAGE if args.size < 2
  get(args[1], args[2] || File.basename(args[1]))
  exit
when '--reg'
  reg(args[1..])
  exit
when '--ivars'
  ivars(args[1..])
  exit
when '--keys'
  abort USAGE if args.size < 2
  keys(args[1..])
  exit
when '--tree'
  tree
  exit
when '--screen'
  abort USAGE if args.size < 2
  screen(args[1])
  exit
end
if args.first == '--put'
  abort USAGE if args.size < 2
  put(args[1], args[2] || File.basename(args[1]))
  exit
end
log = 0
if (i = args.index('--log'))
  log = Float(args[i + 1])
  args.slice!(i, 2)
end
upload(args.first || File.join(__dir__, '../../build-sl6806/app'), log)

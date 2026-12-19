#!/usr/bin/env ruby
# frozen_string_literal: true

# Push files onto a Maix Amigo's microSD card over USB-CDC serial.
#
# Talks to the `maix_sd_upload` PlatformIO environment (app/wio/src/maix_sd_upload_main.cxx, which documents the
# protocol), a throwaway firmware that receives a file over Serial and writes it to SD, for a dev machine with a board
# but no card reader. Flash that environment first (`pio run -e maix_sd_upload -t upload --upload-port /dev/ttyUSB1`),
# run this, then reflash the real firmware.
#
# PING is the same as scripts/wio/sd_upload.rb's; the rest is this board's own protocol, so the two are not
# wire-compatible. The defaults differ too: the K210 download/console port, at 1500000 baud.
#
# Usage:
#   scripts/maix/sd_upload.rb [--port /dev/ttyUSB1] [--baud 1500000] [--exclude GLOB] [--skip-existing]
#       LOCAL:REMOTE [LOCAL:REMOTE ...]
#
# A LOCAL directory is sent with everything under it, below REMOTE. Names may be long and Japanese (UTF-8). --exclude
# matches a path relative to that directory, or one of its leading directories, ignoring case. --skip-existing leaves a
# file alone when the card already holds one of the same size, to resume a broken transfer.
#
# Example (a game for the maix_game_sd firmware, which reads /sd/game):
#   scripts/maix/sd_upload.rb --exclude Music --exclude Sound --exclude '*.exe' --exclude '*.dll' \
#       path/to/game:/sd/game
require 'optparse'
require 'zlib'
require_relative '../serial/tty_port'

# Must match maix_sd_upload_main.cxx's kChunk: the firmware buffers one chunk before an SD write and sends CHUNK_OK
# only after it, so a bigger piece would overrun its RX ring buffer during that write.
CHUNK_SIZE = 2048

# The firmware's UARTHS receive ISR drops 0x00 bytes.
def escape(bytes)
  bytes.gsub(/[\x00\x01]/n) { |c| c.getbyte(0).zero? ? "\x01\x01".b : "\x01\x02".b }
end

def read_line(ser, timeout = 10)
  line = ser.readline(timeout) or raise "timed out waiting for a reply, got #{ser.pending.inspect}"
  line.force_encoding(Encoding::ASCII_8BIT).strip
end

def card_size(ser, remote_path)
  ser.write("STAT #{remote_path}\n".b)
  reply = read_line(ser)
  return nil if reply == 'NONE'
  raise "STAT #{remote_path}: #{reply.inspect}" unless reply.start_with?('SIZE ')

  Integer(reply.split[1], 10)
end

def put_file(ser, local_path, remote_path)
  data = File.binread(local_path)

  ser.write("PUT2 #{remote_path} #{data.bytesize}\n".b)
  reply = read_line(ser)
  raise "PUT2 #{remote_path} rejected: #{reply}" unless reply == 'OK'

  total = data.bytesize
  (0...total).step(CHUNK_SIZE) do |i|
    ser.write(escape(data.byteslice(i, CHUNK_SIZE)))
    next unless i + CHUNK_SIZE < total

    reply = read_line(ser)
    raise "PUT2 #{remote_path}: expected CHUNK_OK, got #{reply.inspect}" unless reply == 'CHUNK_OK'
  end

  reply = read_line(ser)
  word, written, crc = reply.split
  raise "PUT2 #{remote_path} failed: #{reply}" unless word == 'DONE'
  raise "PUT2 #{remote_path}: wrote #{written} of #{total} bytes" unless Integer(written, 10) == total
  raise "PUT2 #{remote_path}: CRC mismatch, the card's copy is corrupt" unless Integer(crc, 16) == Zlib.crc32(data)
end

# [local, remote] for every file a LOCAL:REMOTE spec names.
def files_of(local, remote, excludes)
  return [[local, remote]] unless File.directory?(local)

  Dir.glob('**/*', File::FNM_DOTMATCH, base: local).sort.filter_map do |rel|
    path = File.join(local, rel)
    next unless File.file?(path)

    parts = rel.split('/')
    leading = (1..parts.size).map { |n| parts.first(n).join('/') }
    next if excludes.any? { |glob| leading.any? { |p| File.fnmatch?(glob, p, File::FNM_CASEFOLD) } }

    [path, "#{remote.chomp('/')}/#{rel}"]
  end
end

port = '/dev/ttyUSB1'
baud = 1_500_000
excludes = []
skip_existing = false
parser = OptionParser.new do |o|
  o.banner = 'usage: sd_upload.rb [options] LOCAL:REMOTE [LOCAL:REMOTE ...]'
  o.on('--port PORT') { |v| port = v }
  o.on('--baud BAUD', Integer) { |v| baud = v }
  o.on('--exclude GLOB') { |v| excludes << v }
  o.on('--skip-existing') { skip_existing = true }
end
parser.parse!
usage_error = lambda do |message|
  warn parser.banner
  warn "sd_upload.rb: error: #{message}"
  exit 2
end
usage_error.call('the following arguments are required: LOCAL:REMOTE') if ARGV.empty?

files = ARGV.flat_map do |spec|
  usage_error.call("expected LOCAL:REMOTE, got #{spec.inspect}") unless spec.include?(':')
  files_of(*spec.split(':', 2), excludes)
end
usage_error.call('nothing to send') if files.empty?

ser = TtyPort.new(port, baud: baud)
begin
  # Opening the port resets the K210; give the loader time to boot and drop any bytes the reset shook loose, or the
  # first PING can arrive garbled mid-boot and come back "ERR unknown command".
  sleep 3
  ser.iflush
  ser.write("PING\n")
  reply = read_line(ser)
  abort "board did not report a usable SD card: #{reply.inspect}" unless reply == 'PONG SD_OK'

  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  sent = 0
  files.each_with_index do |(local, remote), i|
    size = File.size(local)
    if skip_existing && card_size(ser, remote) == size
      puts "[#{i + 1}/#{files.size}] #{remote} already there"
      next
    end
    put_file(ser, local, remote)
    sent += size
    rate = sent / 1024.0 / (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
    puts format('[%<n>d/%<all>d] %<from>s -> %<to>s (%<size>d bytes, %<rate>.0f KiB/s)',
                n: i + 1, all: files.size, from: local, to: remote, size: size, rate: rate)
  end
ensure
  ser.close
end

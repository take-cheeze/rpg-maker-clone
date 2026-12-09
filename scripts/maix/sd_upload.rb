#!/usr/bin/env ruby
# frozen_string_literal: true

# Push files onto a Maix Amigo's microSD card over USB-CDC serial.
#
# Talks to the `maix_sd_upload` PlatformIO environment (app/wio/src/maix_sd_upload_main.cxx), a throwaway firmware
# that receives a file over Serial and writes it to SD, for a dev machine with a board but no card reader. Flash that
# environment first (`pio run -e maix_sd_upload -t upload --upload-port /dev/ttyUSB1`), run this, then reflash the
# real firmware (`maix_game` or `maix_amigo`).
#
# PING is byte-identical to scripts/wio/sd_upload.rb's (see app/wio/src/sd_upload_main.cxx), but PUT's data phase is
# this board's own protocol (maix_sd_upload_main.cxx's header comment says why: a K210 UARTHS quirk), so the two are
# not wire-compatible there. The defaults differ too: the K210 download/console port, at 1500000 baud (see
# maix_sd_upload_main.cxx's setup() for why that rate is safe).
#
# Usage:
#   scripts/maix/sd_upload.rb [--port /dev/ttyUSB1] [--baud 1500000] LOCAL:REMOTE [LOCAL:REMOTE ...]
#
# Example (game data for the maix_game_sd firmware, which reads GAME_DIR /sd/maixgame):
#   ruby scripts/gen/maix-hello-game.rb /tmp/maixhello
#   scripts/maix/sd_upload.rb \
#       /tmp/maixhello/RPG_RT.ldb:/sd/maixgame/RPG_RT.ldb \
#       /tmp/maixhello/RPG_RT.lmt:/sd/maixgame/RPG_RT.lmt \
#       /tmp/maixhello/Title/maix.png:/sd/maixgame/Title/maix.png
#
# Remote paths must be 8.3: the bundled sdfat has no long-filename support (SdFile::make83Name rejects anything past
# 8 chars before the dot), so keep every path component short.
require 'optparse'
require_relative '../serial/tty_port'

# Must match maix_sd_upload_main.cxx's kChunk: the firmware buffers one chunk's decoded bytes before an SD write and
# sends CHUNK_OK only after it, so a bigger piece would overrun its RX ring buffer during that write.
CHUNK_SIZE = 2048

def read_line(ser, timeout = 10)
  line = ser.readline(timeout) or raise "timed out waiting for a reply, got #{ser.pending.inspect}"
  line.force_encoding(Encoding::ASCII_8BIT).strip
end

def put_file(ser, local_path, remote_path)
  data = File.binread(local_path)

  ser.write("PUT #{remote_path} #{data.bytesize}\n".b)
  reply = read_line(ser)
  raise "PUT #{remote_path} rejected: #{reply}" unless reply == 'OK'

  # Hex on the wire (two lowercase chars per byte): the framework's UARTHS receive ISR drops 0x00 bytes, so raw binary
  # never arrives intact. Each chunk waits for CHUNK_OK, pacing around the SD write stall; the last one gets none --
  # the firmware goes straight to DONE.
  total = data.bytesize
  (0...total).step(CHUNK_SIZE) do |i|
    ser.write(data.byteslice(i, CHUNK_SIZE).unpack1('H*'))
    next unless i + CHUNK_SIZE < total

    reply = read_line(ser)
    raise "PUT #{remote_path}: expected CHUNK_OK, got #{reply.inspect}" unless reply == 'CHUNK_OK'
  end

  reply = read_line(ser)
  raise "PUT #{remote_path} failed: #{reply}" unless reply.start_with?('DONE')

  written = Integer(reply.split[1], 10)
  raise "PUT #{remote_path}: wrote #{written} of #{total} bytes" unless written == total

  puts "#{local_path} -> #{remote_path} (#{written} bytes)"
end

port = '/dev/ttyUSB1'
baud = 1_500_000
parser = OptionParser.new do |o|
  o.banner = 'usage: sd_upload.rb [--port PORT] [--baud BAUD] LOCAL:REMOTE [LOCAL:REMOTE ...]'
  o.on('--port PORT') { |v| port = v }
  o.on('--baud BAUD', Integer) { |v| baud = v }
end
parser.parse!
usage_error = lambda do |message|
  warn parser.banner
  warn "sd_upload.rb: error: #{message}"
  exit 2
end
usage_error.call('the following arguments are required: LOCAL:REMOTE') if ARGV.empty?

pairs = ARGV.map do |spec|
  usage_error.call("expected LOCAL:REMOTE, got #{spec.inspect}") unless spec.include?(':')
  spec.split(':', 2)
end

ser = TtyPort.new(port, baud: baud)
begin
  # Opening the port resets the K210; give the loader time to boot and drop any bytes the reset shook loose, or the
  # first PING can arrive garbled mid-boot and come back "ERR unknown command".
  sleep 3
  ser.iflush
  ser.write("PING\n")
  reply = read_line(ser)
  abort "board did not report a usable SD card: #{reply.inspect}" unless reply == 'PONG SD_OK'

  pairs.each { |local, remote| put_file(ser, local, remote) }
ensure
  ser.close
end

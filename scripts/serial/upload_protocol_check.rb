#!/usr/bin/env ruby
# frozen_string_literal: true

# Runs the three serial uploaders (scripts/wio/sd_upload.rb, scripts/maix/sd_upload.rb,
# scripts/sl6806/serial_upload.rb) against fake boards on a pty and checks what lands on the "card" or "flash". The
# fakes follow the scripts' side of each protocol, so this pins the framing, not the firmware.
require 'fileutils'
require 'io/console'
require 'open3'
require 'pty'
require 'rbconfig'
require 'tmpdir'
require 'zlib'

module UploadProtocolCheck
  ROOT = File.expand_path('../..', __dir__)

  # One fake board on a pty master; `received` is every byte the script sent it.
  class Board
    attr_reader :received

    def initialize(master)
      @master = master
      @buf = +''.b
      @received = +''.b
      @stop = false
    end

    def stop!
      @stop = true
    end

    def send(bytes)
      @master.write(bytes)
      @master.flush
    end

    def take(size)
      fill { @buf.bytesize >= size }
      @buf.slice!(0, size)
    end

    def line
      fill { @buf.include?("\n") }
      @buf.slice!(0..@buf.index("\n")).chomp
    end

    def skip_past(marker)
      fill { @buf.include?(marker) }
      @buf.slice!(0, @buf.index(marker) + marker.bytesize)
    end

    private

    def fill
      until yield
        raise StopIteration if @stop && !IO.select([@master], nil, nil, 0)
        next unless IO.select([@master], nil, nil, 0.05)

        chunk = @master.read_nonblock(65_536, exception: false)
        next unless chunk.is_a?(String)

        @buf << chunk
        @received << chunk
      end
    end
  end

  module_function

  # Runs `cmd` (with `env`) against a board driven by `device`, which gets the Board. Returns [status, stdout+stderr,
  # board].
  def run(cmd, device, env: {})
    master, slave = PTY.open
    slave.raw!
    board = Board.new(master)
    thread = Thread.new do
      device.call(board)
    rescue StopIteration
      nil
    end
    out, status = Open3.capture2e(env.merge('SL6806_PORT' => slave.path), *cmd.map { |a| a.gsub('%PORT%', slave.path) })
    board.stop!
    thread.join(5) or raise 'the fake board never stopped'
    thread.value
    [status, out, board]
  ensure
    [master, slave].each { |io| io&.close unless io&.closed? }
  end

  def wio_device(files)
    lambda do |b|
      loop do
        case b.line
        when '' then next
        when 'PING' then b.send("PONG SD_OK\n")
        when /\APUT (\d+) (.+)\z/
          size = Integer(::Regexp.last_match(1))
          path = ::Regexp.last_match(2).dup.force_encoding(Encoding::UTF_8)
          b.send("OK\n")
          got = +''.b
          while got.bytesize < size
            n = [4096, size - got.bytesize].min
            n -= 1 if n < 4096 && (n % 64).zero?
            got << b.take(n)
            b.send("+\n")
          end
          files[path] = got
          b.send("DONE #{size}\n")
        else b.send("ERR unknown command\n")
        end
      end
    end
  end

  def maix_device(files)
    lambda do |b|
      loop do
        case b.line
        when 'PING' then b.send("PONG SD_OK\n")
        when /\ASTAT (.+)\z/
          got = files[::Regexp.last_match(1).dup.force_encoding(Encoding::UTF_8)]
          b.send(got ? "SIZE #{got.bytesize}\n" : "NONE\n")
        when /\APUT2 (.+) (\d+)\z/
          path = ::Regexp.last_match(1).dup.force_encoding(Encoding::UTF_8)
          size = Integer(::Regexp.last_match(2))
          b.send("OK\n")
          got = +''.b
          while got.bytesize < size
            n = [2048, size - got.bytesize].min
            n.times do
              byte = b.take(1).getbyte(0)
              raise 'a zero byte on the wire' if byte.zero?

              byte = b.take(1).getbyte(0) - 1 if byte == 1
              got << byte.chr
            end
            b.send("CHUNK_OK\n") if got.bytesize < size
          end
          files[path] = got
          b.send("DONE #{size} #{Zlib.crc32(got).to_s(16)}\n")
        else b.send("ERR unknown command\n")
        end
      end
    end
  end

  # flash: a String standing for the whole chip; card: name => bytes; regs: address => value; log: what the "new
  # firmware" prints after R.
  def sl6806_device(flash, card, regs: {}, log: nil)
    lambda do |b|
      b.skip_past("sl6806-update\n")
      b.send("UPDATE READY\n")
      ok = "\0".b
      crc_ok = ->(data) { b.take(4).unpack1('V') == Zlib.crc32(data) ? ok : "\x02".b }
      pending = nil
      loop do
        case b.take(1)
        when 'P'
          payload = b.take(b.take(4).unpack1('V'))
          b.send(crc_ok.call(payload))
        when 'C'
          addr, size = b.take(8).unpack('VV')
          b.send(ok + [Zlib.crc32(flash.byteslice(addr, size))].pack('V'))
        when 'E'
          addr, size = b.take(8).unpack('VV')
          flash[addr, size] = "\xff".b * size
          b.send(ok)
        when 'W'
          addr, size = b.take(8).unpack('VV')
          data = b.take(size)
          status = crc_ok.call(data)
          flash[addr, size] = data if status == ok
          b.send(status)
        when 'R'
          b.send(ok)
          next unless log

          sleep 1
          5.times do
            b.send(log)
            sleep 0.2
          end
        when 'F'
          size, name_size = b.take(6).unpack('Vv')
          name = b.take(name_size)
          pending = [name, +''.b, size]
          b.send(card.key?(name) ? "\x09".b : ok)
        when 'D'
          data = b.take(b.take(4).unpack1('V'))
          status = crc_ok.call(data)
          pending[1] << data if status == ok
          b.send(status)
        when 'K'
          card[pending[0]] = pending[1]
          b.send(pending[1].bytesize == pending[2] ? ok : "\x08".b)
        when 'V'
          name = b.take(b.take(2).unpack1('v'))
          b.send(ok + [Zlib.crc32(card.fetch(name))].pack('V'))
        when 'G'
          data = card.fetch(b.take(b.take(2).unpack1('v')))
          b.send(ok + [data.bytesize].pack('V') + data + ok + [Zlib.crc32(data)].pack('V'))
        when 'M' then b.send(ok + [regs.fetch(b.take(4).unpack1('V'))].pack('V'))
        when 'S'
          addr, value = b.take(8).unpack('VV')
          regs[addr] = value
          b.send(ok)
        when 'H' then b.send(ok + [64_000_000].pack('V'))
        when 'X' then b.send(ok)
        else raise 'unknown frame'
        end
      end
    end
  end

  def pattern(size, seed)
    Random.new(seed).bytes(size)
  end

  # The game folder, files and expected card contents the wio and maix scenarios use.
  def wio_tree(dir)
    files = { 'a.bin' => 0, 'b/深い/名前.txt' => 64, 'b/c.bin' => 128, 'b/d.bin' => 4096, 'e.bin' => 4097,
              'f.bin' => 8192 + 64, 'Map0001.lmu' => 5000 }
    files.each_with_index do |(rel, size), i|
      path = File.join(dir, 'game', rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, pattern(size, i))
    end
    File.binwrite(File.join(dir, 'qspi.bin'), pattern(300, 99))
    expect = files.to_h { |rel, _| ["/rpg2k/#{rel}", File.binread(File.join(dir, 'game', rel))] }
    expect['/qspi.bin'] = File.binread(File.join(dir, 'qspi.bin'))
    [["#{dir}/game:/rpg2k/", "#{dir}/qspi.bin:/qspi.bin"], expect]
  end

  # A game folder with long Japanese names and excluded parts; returns the script's arguments and the card it expects.
  def maix_tree(dir)
    sizes = { 'RPG_RT.ldb' => 5000, 'RPG_RT.lmt' => 2048, 'one.bin' => 1, 'two words.bin' => 2049,
              'System/システム.png' => 4096, 'Title/Nepheshel_logo.png' => 300, 'Music/戦闘.mid' => 10,
              'Player.exe' => 10 }
    sizes.each_with_index do |(rel, size), i|
      path = File.join(dir, 'maixgame', rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, i == 2 ? "\0".b : pattern(size, i))
    end
    kept = sizes.keys - ['Music/戦闘.mid', 'Player.exe']
    want = kept.to_h { |rel| ["/sd/game/#{rel}", File.binread(File.join(dir, 'maixgame', rel))] }
    [['--exclude', 'music', '--exclude', '*.exe', "#{dir}/maixgame:/sd/game"], want]
  end

  # An app build dir plus a flash image holding an older build: sectors 1 and 3..4 differ.
  def sl6806_app(dir)
    payload = pattern(700, 1)
    xip = pattern(0x1800, 2)
    game = pattern(0x3200, 3)
    { 'payload.bin' => payload, 'xip.bin' => xip, 'game.bin' => game }.each { |f, d| File.binwrite(File.join(dir, f), d) }
    region = xip + ("\0".b * 0x800) + game
    region << ("\0".b * (-region.bytesize % 0x1000))
    flash = "\xff".b * 0x400000
    flash[0x10000, region.bytesize] = region
    [0x1000, 0x3000, 0x4000].each { |off| flash[0x10000 + off + 5] = "\x55".b }
    [flash, region]
  end

  def expect(cond, message)
    return if cond

    warn "upload_protocol_check: FAIL: #{message}"
    exit 1
  end

  def main
    ruby = RbConfig.ruby
    Dir.mktmpdir('upload_protocol_check') do |dir|
      args, want = wio_tree(dir)
      card = {}
      status, out, = run([ruby, "#{ROOT}/scripts/wio/sd_upload.rb", '--port', '%PORT%', *args], wio_device(card))
      expect(status.success?, "wio sd_upload failed:\n#{out}")
      expect(card == want, "wio card holds #{card.keys.inspect}, want #{want.keys.inspect}")
      order = %w[Map0001.lmu a.bin e.bin f.bin b/c.bin b/d.bin b/深い/名前.txt].map { |r| "/rpg2k/#{r}" } + ['/qspi.bin']
      expect(card.keys == order, "wio upload order #{card.keys.inspect}")

      card = {}
      args, want = maix_tree(dir)
      maix = [ruby, "#{ROOT}/scripts/maix/sd_upload.rb", '--port', '%PORT%']
      status, out, = run(maix + args, maix_device(card))
      expect(status.success?, "maix sd_upload failed:\n#{out}")
      expect(card == want, "maix card holds #{card.keys.inspect}, want #{want.keys.inspect}")
      card['/sd/game/one.bin'] = ''.b
      status, out, board = run(maix + ['--skip-existing', *args], maix_device(card))
      expect(status.success? && card == want && board.received.scan('PUT2 ').size == 1,
             "maix sd_upload --skip-existing:\n#{out}")

      flash, region = sl6806_app(dir)
      status, out, = run([ruby, "#{ROOT}/scripts/sl6806/serial_upload.rb", dir, '--log', '2.5'],
                         sl6806_device(flash, {}, log: "new firmware log\n"))
      expect(status.success?, "sl6806 update failed:\n#{out}")
      expect(flash.byteslice(0x10000, region.bytesize) == region, 'sl6806 flash does not hold the new build')
      expect(out.include?('flash 0x11000..0x12000 written and verified') &&
             out.include?('flash 0x13000..0x15000 written and verified') && out.include?('new firmware log'),
             "sl6806 update output:\n#{out}")

      sd = {}
      File.binwrite(File.join(dir, 'wio_bitmaps.bin'), pattern(5000, 7))
      put = [ruby, "#{ROOT}/scripts/sl6806/serial_upload.rb", '--put', File.join(dir, 'wio_bitmaps.bin'), '画像.bin']
      status, out, = run(put, sl6806_device(flash, sd))
      expect(status.success?, "sl6806 --put failed:\n#{out}")
      expect(sd == { '画像.bin'.b => File.binread(File.join(dir, 'wio_bitmaps.bin')) }, 'sl6806 card contents')
      status, out, = run(put, sl6806_device(flash, sd))
      expect(!status.success? && out.include?('that name is taken'), "sl6806 --put over a taken name:\n#{out}")

      got = File.join(dir, 'got.bin')
      status, out, = run([ruby, "#{ROOT}/scripts/sl6806/serial_upload.rb", '--get', '画像.bin', got],
                         sl6806_device(flash, sd))
      expect(status.success? && File.binread(got) == sd['画像.bin'.b], "sl6806 --get:\n#{out}")

      regs = { 0x40080040 => 9 }
      status, out, = run([ruby, "#{ROOT}/scripts/sl6806/serial_upload.rb", '--reg', '40080040', '40080040=5', 'hz'],
                         sl6806_device(flash, sd, regs: regs))
      expect(status.success? && regs[0x40080040] == 5 && out.include?('0x40080040 = 0x00000009') &&
             out.include?('core clock: 64000000 Hz'), "sl6806 --reg:\n#{out}")
    end
    puts 'upload_protocol_check: OK'
  end
end

UploadProtocolCheck.main if $PROGRAM_NAME == __FILE__

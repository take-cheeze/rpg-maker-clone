# frozen_string_literal: true

# WIO_FLASH: writes a UF2 to a Wio Terminal. A board running an app is first touched at 1200 bps with DTR
# toggled (the bootloader's entry), then the UF2 is written raw to its drive (label Arduino, 8 MB, model
# *Wio*/*inal*), and the script waits for the app to come back. Refuses to run while fwupd is up: its uf2 plugin
# wedges the bootloader on Linux (see the project notes on flashing).
#
#   ruby scripts/wio/wio_flash.rb FIRMWARE.uf2
require 'fiddle'

require_relative 'wio_serial'

TIOCMBIS = 0x5416
TIOCMBIC = 0x5417
TIOCM_DTR = 2

def lsusb_has?(id)
  `lsusb`.include?(id)
end

def find_drive
  `lsblk -dbrno NAME,SIZE,MODEL`.each_line do |line|
    name, size, model = line.split(' ', 3)
    next unless size.to_i.positive? && size.to_i <= 16 * 1024 * 1024
    next unless `lsblk -no LABEL /dev/#{name} 2>/dev/null`.lines.first.to_s.strip == 'Arduino'
    next unless model.to_s.match?(/Wio|inal/)

    return "/dev/#{name}"
  end
  nil
end

def touch_1200
  port = WioSerial.port
  abort 'no serial port to touch' unless File.exist?(port)
  abort "stty could not set 1200 bps on #{port}" unless system('stty', '-F', port, '1200', 'raw', '-echo')

  fd = IO.sysopen(port, File::RDWR | File::NOCTTY)
  libc = Fiddle.dlopen(nil)
  ioctl = Fiddle::Function.new(libc['ioctl'], [Fiddle::TYPE_INT, Fiddle::TYPE_LONG, Fiddle::TYPE_VOIDP],
                               Fiddle::TYPE_INT)
  bits = Fiddle::Pointer.malloc(4)
  bits[0, 4] = [TIOCM_DTR].pack('V')
  ioctl.call(fd, TIOCMBIS, bits)
  sleep 0.1
  ioctl.call(fd, TIOCMBIC, bits)
  IO.new(fd).close
end

def wait_for(seconds)
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
  until yield
    return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

    sleep 0.3
  end
  true
end

abort 'usage: wio_flash.rb FIRMWARE.uf2' unless ARGV.size == 1
uf2 = ARGV[0]
abort 'fwupd is running: not writing' if system('pgrep', '-x', 'fwupd', out: File::NULL)

touch_1200 unless lsusb_has?('2886:002d')
drive = nil
wait_for(45) { (drive = find_drive) && File.writable?(drive) }
abort 'no bootloader drive' unless drive && File.writable?(drive)
system('udevadm', 'settle', '-t', '10')
sleep 2

File.open(drive, 'r+b') do |f|
  f.sync = true
  f.seek(1000 * 512)
  f.write(File.binread(uf2))
  f.fsync
end
abort 'board did not come back' unless wait_for(45) { lsusb_has?('2886:802d') && File.exist?(WioSerial.port) }
sleep 1
puts "flashed #{File.basename(uf2)}"

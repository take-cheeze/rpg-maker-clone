#!/usr/bin/env ruby
# frozen_string_literal: true

# WIO_SD's patched copy of Seeed_Arduino_FS for app/wio/wio_sd.py: FatFs and the SPI card driver with a UTF-16
# ffconf.h (the card's long names are, and the engine's paths are UTF-8), FAT12/16/32 only and one 512-byte sector
# window shared by every open file. It writes (the game's saves, SAVE_FILE in app/wio/src/wio_sd.cxx), with
# f_rename/f_unlink/f_stat.
#
# Usage: wio_sd.rb SRC DST  copies SRC (the library's src/) to DST, patched, and prints the sources to build.
require 'fileutils'

SOURCES = %w[fatfs/ff.c fatfs/ccsbcs.c fatfs/diskio.c SD/Seeed_sdcard_hal.cpp SD/sd_diskio_crc.c].freeze
HEADERS = %w[Seeed_FS.h fatfs/ff.h fatfs/integer.h fatfs/diskio.h SD/Seeed_sdcard_hal.h].freeze
FFCONF = {
  '_FS_READONLY' => '0',
  '_FS_MINIMIZE' => '0', # f_rename, f_unlink and f_stat (SAVE_FILE)
  '_USE_STRFUNC' => '0',
  '_USE_FIND' => '0',
  '_USE_MKFS' => '0',
  '_USE_FASTSEEK' => '1', # FAST_SEEK in app/wio/src/wio_sd.cxx
  '_USE_EXPAND' => '0',
  '_USE_CHMOD' => '0',
  '_USE_FORWARD' => '0',
  '_USE_LFN' => '2', # the name buffer on the stack, only during a lookup
  '_MAX_LFN' => '127', # names of RPG2k games are short; the buffer is 2 bytes a unit, on the stack of the deepest call
  '_LFN_UNICODE' => '1',
  '_FS_RPATH' => '0',
  '_VOLUMES' => '1',
  '_MAX_SS' => '512',
  '_FS_TINY' => '1',
  '_FS_EXFAT' => '0'
}.freeze
# _T() pastes L onto its argument, which is not a literal in the drive names.
DRIVE_NAME = /_T\(char\(('0' \+ _?pdrv)\)\)/
DRIVE_NAMES = { 'SD/Seeed_sdcard_hal.cpp' => 2, 'Seeed_FS.h' => 1 }.freeze

# The sources are Latin-1 C, read with their line ends made "\n".
def read(path) = File.binread(path).gsub(/\r\n?/, "\n")

# Unchanged files keep their mtime, so SCons does not rebuild them.
def write_if_changed(path, text)
  return if File.file?(path) && File.binread(path) == text

  File.binwrite(path, text)
end

def patched_copy(src, dst)
  %w[fatfs SD].each { |rel| FileUtils.mkdir_p(File.join(dst, rel)) }
  (SOURCES + HEADERS).each do |rel|
    text = read(File.join(src, rel))
    n = text.scan(DRIVE_NAME).size
    abort "wio_sd: #{rel} changed: #{n} _T(char(...)) drive names" if n != DRIVE_NAMES.fetch(rel, 0)
    text = text.gsub(DRIVE_NAME) { "(TCHAR)(#{::Regexp.last_match(1)})" }
    if rel == 'SD/Seeed_sdcard_hal.cpp'
      # One volume, not two.
      old = 's_cards[_VOLUMES] = {NULL, NULL};'
      abort "wio_sd: #{rel} changed: expected #{old}" if text.scan(old).size != 1
      text = text.sub(old, 's_cards[_VOLUMES] = {};')
    end
    write_if_changed(File.join(dst, rel), text)
  end
  text = read(File.join(src, 'fatfs/ffconf.h'))
  FFCONF.each do |name, value|
    re = /^(#define\s+#{name}\s+)\S+/
    abort "wio_sd: ffconf.h has no single #define #{name}" if text.scan(re).size != 1
    text = text.sub(re) { "#{::Regexp.last_match(1)}#{value}" }
  end
  write_if_changed(File.join(dst, 'fatfs/ffconf.h'), text)
end

if $PROGRAM_NAME == __FILE__
  abort "usage: #{$PROGRAM_NAME} SRC DST" unless ARGV.size == 2
  abort "wio_sd: no #{ARGV[0]} (the env's lib_deps installs it)" unless File.directory?(ARGV[0])
  patched_copy(ARGV[0], ARGV[1])
  puts SOURCES
end

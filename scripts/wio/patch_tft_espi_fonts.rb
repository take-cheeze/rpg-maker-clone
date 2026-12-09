#!/usr/bin/env ruby
# frozen_string_literal: true

# app/wio/patch_tft_espi_fonts.py's patch: wraps Seeed_Arduino_LCD's LOAD_GLCD and LOAD_FONT2/4/6/7/8 #defines in
# User_Setup.h in `#ifndef RPGMAKER_WIO_TFT_NO_EXTRA_FONTS`, a no-op unless a build defines it. That header cannot be
# overridden from build_flags (TFT_Interface.h includes it unconditionally), so the installed package is patched in
# place. Idempotent: the guard lines mark what is done.
#
# Usage: patch_tft_espi_fonts.rb FRAMEWORK_DIR (framework-arduino-samd-seeed)

GUARD = 'RPGMAKER_WIO_TFT_NO_EXTRA_FONTS'
# The marker names the hook, as in packages patched before this script existed.
OPEN = "#ifndef #{GUARD} // added by app/wio/patch_tft_espi_fonts.py".freeze
CLOSE = "#endif // #{GUARD} (app/wio/patch_tft_espi_fonts.py)".freeze
GLCD_PREFIX = '#define LOAD_GLCD'
FONT_LINES = [
  '#define LOAD_FONT2  // Font 2.',
  '#define LOAD_FONT4  // Font 4.',
  '#define LOAD_FONT6  // Font 6.',
  '#define LOAD_FONT7  // Font 7.',
  '#define LOAD_FONT8  // Font 8.'
].freeze

def patch_user_setup(path)
  lines = File.binread(path).gsub(/\r\n?/, "\n").split("\n", -1)
  changed = false
  glcd = lines.index { |line| line.start_with?(GLCD_PREFIX) }
  if glcd && !(glcd.positive? && lines[glcd - 1].include?(GUARD))
    lines.insert(glcd + 1, CLOSE)
    lines.insert(glcd, OPEN)
    changed = true
  end

  done = lines.each_index.any? do |i|
    lines[i].include?(GUARD) && !(i + 1 < lines.size ? lines[i + 1] : '').include?('LOAD_GLCD')
  end
  unless done
    idx = FONT_LINES.map { |prefix| lines.index { |line| line.start_with?(prefix) } }
    unless idx.none?(&:nil?) && idx == (idx[0]...(idx[0] + idx.size)).to_a
      abort 'Seeed_Arduino_LCD User_Setup.h font block not found as 5 consecutive lines -- library version changed?'
    end
    lines.insert(idx[-1] + 1, CLOSE)
    lines.insert(idx[0], OPEN)
    changed = true
  end
  File.binwrite(path, lines.join("\n")) if changed
end

if $PROGRAM_NAME == __FILE__
  abort "usage: #{$PROGRAM_NAME} FRAMEWORK_DIR" unless ARGV.size == 1
  path = File.join(ARGV[0], 'libraries', 'Seeed_Arduino_LCD', 'User_Setup.h')
  patch_user_setup(path) if File.file?(path)
end

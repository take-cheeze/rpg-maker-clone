#!/usr/bin/env ruby
# frozen_string_literal: true

# STABLE_GLOB (scripts/wio/qspi_xip_hot.rb): a hot-list line keeps naming its function across a rebuild that
# clones the function differently, and does not widen to unrelated functions.
#
#   ruby scripts/wio/qspi_xip_hot_check.rb      # pure Ruby

require 'tempfile'
require_relative 'qspi_xip_hot'

$failures = 0
def check(name, ok, detail = nil)
  if ok
    puts "ok   #{name}"
  else
    $failures += 1
    puts "FAIL #{name}#{detail ? " -- #{detail}" : ''}"
  end
end

# [name before, the same function after a rebuild, an unrelated function the line must not match]
CASES = [
  %w[_Z37RGSS__Audio_singleton_bgm_volume_impl9mrb_valueS_.isra.0
     _Z37RGSS__Audio_singleton_bgm_volume_impl9mrb_value
     _Z38RGSS__Audio_singleton_bgm_volume2_impl9mrb_value],
  %w[_ZN4rgss3gfx12_GLOBAL__N_110image_areaEPKNS0_4NodeERKNS1_6TargetE.constprop.1
     _ZN4rgss3gfx12_GLOBAL__N_110image_areaEPKNS0_4NodeE
     _ZN4rgss3gfx12_GLOBAL__N_111image_area2EPKNS0_4NodeE],
  %w[some_c_function.part.0 some_c_function.part.3 some_c_function_two]
].freeze

CASES.each do |before, after, other|
  glob = stable_glob(before)
  check("#{glob} matches #{before}", File.fnmatch(glob, before))
  check("#{glob} matches #{after}", File.fnmatch(glob, after))
  check("#{glob} does not match #{other}", !File.fnmatch(glob, other))
end
check('a plain C name stays exact', stable_glob('rpg_maker_init_lcf') == 'rpg_maker_init_lcf')

# clone_base and placeable_sections (--cold).
{ 'f.isra.0.part.1' => 'f', 'f.constprop.0' => 'f', 'names.75' => 'names', 'f' => 'f', 'A.b' => 'A.b' }.each do |name, base|
  check("#{name} is a clone of #{base}", clone_base(name) == base)
end
Tempfile.create('map') do |f|
  f.write(<<~MAP.gsub(/^\|/, ' '))
    |.text.short    0x00004000       0x10 build/libmruby.a(a.o)
    |.text.a_name_too_long_for_the_line
    |               0x00004010       0x10 /tmp/firmware.ltrans0.ltrans.o
    |.rodata.table  0x00004020       0x10 build/libmruby.a(a.o)
    |.text.app      0x00004030       0x10 build/src/main.cpp.o
  MAP
  f.flush
  placed = placeable_sections(f.path)
  check('the map gives libmruby\'s functions', placed['.text.'] == Set['short', 'a_name_too_long_for_the_line'], placed.inspect)
  check('the map gives libmruby\'s tables', placed['.rodata.'] == Set['table'], placed.inspect)
end

if $failures.zero?
  puts 'qspi_xip_hot_check: PASS'
else
  puts "qspi_xip_hot_check: FAIL (#{$failures})"
  exit 1
end

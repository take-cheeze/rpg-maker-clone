#!/usr/bin/env ruby
# frozen_string_literal: true

# STABLE_GLOB (scripts/wio/qspi_xip_hot.rb): a hot-list line keeps naming its function across a rebuild that
# clones the function differently, and does not widen to unrelated functions.
#
#   ruby scripts/wio/qspi_xip_hot_check.rb      # pure Ruby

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

if $failures.zero?
  puts 'qspi_xip_hot_check: PASS'
else
  puts "qspi_xip_hot_check: FAIL (#{$failures})"
  exit 1
end

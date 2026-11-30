#!/usr/bin/env ruby
# frozen_string_literal: true

# GFX_DIFF: runs mruby-rgss/gfx_diff/gfx_diff over the cases below and compares a
# digest of each run's frame and snapshot hashes with mruby-rgss/gfx_diff/gfx_diff.golden,
# which LVGL 9.5's renderer wrote before the compositor replaced it. Every binary given must match it.
#
#   ruby scripts/gfx/gfx_diff_compare.rb GOLDEN GFX_DIFF...
#   ruby scripts/gfx/gfx_diff_compare.rb --write GOLDEN GFX_DIFF   # record GFX_DIFF's runs
require 'digest'
require 'open3'

write = ARGV.delete('--write')
golden_path, *bins = ARGV
abort 'usage: gfx_diff_compare.rb [--write] GOLDEN GFX_DIFF...' if golden_path.nil? || bins.empty?

MODES = [%w[direct 320 240], %w[partial:24 320 240], %w[partial:10 320 240],
         %w[direct 640 480], %w[partial:40 640 480], %w[direct 816 624]].freeze
CASES = ((1..24).map { |s| ['full', s] } + (1..8).map { |s| ['basic', s] }).flat_map do |feat, seed|
  MODES.map { |m| [feat, *m, seed.to_s, '200'] }
end.freeze

def run(bin, kase)
  feat, mode, w, h, seed, frames = kase
  out, err, st = Open3.capture3(bin, mode, w, h, seed, frames, feat)
  abort "#{bin} #{kase.join(' ')} failed: #{err}" unless st.success?
  abort "#{bin} #{kase.join(' ')} drew no frame" unless out.include?('FH ')
  Digest::SHA256.hexdigest(out)[0, 16]
end

if write
  File.write(golden_path, CASES.map { |k| "#{k.join(' ')} #{run(bins.first, k)}\n" }.join)
  puts "wrote #{CASES.size} cases to #{golden_path}"
  exit
end

golden = File.readlines(golden_path, chomp: true).to_h do |line|
  *k, digest = line.split
  [k, digest]
end
failed = 0
bins.each do |bin|
  bad = CASES.reject { |k| golden[k] == run(bin, k) }
  bad.first(5).each { |k| puts "#{File.basename(bin)}: differs from LVGL on #{k.join(' ')}" }
  puts "#{File.basename(bin)}: #{CASES.size - bad.size} of #{CASES.size} cases match"
  failed += bad.size
end
exit(failed.zero? ? 0 : 1)

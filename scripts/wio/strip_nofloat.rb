# frozen_string_literal: true

# WIO_WORLD_STRIP's no-Float pass (the default; WIO_NO_FLOAT=0 skips it): writes the no-Float copy of one engine mrblib
# file, the same copy the mrbgem build writes under MRB_NO_FLOAT (each gem's gen_*_nofloat.rb). A file without a
# FLOAT-BEGIN block is copied unchanged, as mrbgem.rake leaves it alone.
#
# Usage: ruby strip_nofloat.rb <src.rb> <out.rb>; the generator is chosen by the gem directory in <out.rb>.
require 'fileutils'
require 'open3'
require 'rbconfig'

GENERATORS = {
  'mruby-rpg2k/' => 'mruby-rpg2k/gen_rpg2k_nofloat.rb',
  'mruby-rgss/' => 'mruby-rgss/gen_rgss_nofloat.rb',
  'mruby-lcf/' => 'mruby-lcf/gen_lcf_nofloat.rb'
}.freeze

src = ARGV.fetch(0)
out = ARGV.fetch(1)
FileUtils.mkdir_p(File.dirname(out))

unless File.read(src, encoding: 'UTF-8').match?(/# FLOAT-(?:CODEC-)?BEGIN\b/)
  FileUtils.cp(src, out)
  exit 0
end

root = File.expand_path('../..', __dir__)
_prefix, gen = GENERATORS.find { |p, _| out.include?("/#{p}") }
abort "strip_nofloat: no no-Float generator for #{out}" unless gen

_o, err, status = Open3.capture3(RbConfig.ruby, File.join(root, gen), src, out)
abort "strip_nofloat: #{gen} failed on #{src}:\n#{err}" unless status.success?

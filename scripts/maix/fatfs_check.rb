#!/usr/bin/env ruby
# frozen_string_literal: true

# Builds the Maix Amigo's SD file layer (app/wio/src/maix_fs.cxx, FatFs with app/maix/fatfs/ffconf.h) for the host and
# runs it on a RAM disk. Usage: fatfs_check.rb [GAME_DIR] -- also round-trips that game's files through the volume.
# Needs the 3rd/fatfs submodule and a C/C++ compiler (CC, CXX).
require 'fileutils'
require 'tmpdir'

root = File.expand_path('../..', __dir__)
source = "#{root}/3rd/fatfs/source"
abort 'fatfs_check: 3rd/fatfs is not checked out' unless File.file?("#{source}/ff.c")

def sh(*cmd)
  system(*cmd) or abort "fatfs_check: failed: #{cmd.join(' ')}"
end

Dir.mktmpdir('fatfs_check') do |dir|
  %w[ff.c ff.h ffunicode.c diskio.h].each { |f| FileUtils.cp("#{source}/#{f}", dir) }
  FileUtils.cp("#{root}/app/maix/fatfs/ffconf.h", dir)
  flags = ['-g', '-O1', '-fsanitize=address,undefined', '-DMAIX_FATFS_MKFS=1', '-DMAIX_WITH_SD', "-I#{dir}",
           "-I#{root}/app/wio/src"]
  objs = %w[ff ffunicode].map do |name|
    obj = "#{dir}/#{name}.o"
    sh ENV.fetch('CC', 'cc'), *flags, '-c', "#{dir}/#{name}.c", '-o', obj
    obj
  end
  sh ENV.fetch('CXX', 'c++'), '-std=gnu++17', '-Wall', '-Wextra', '-Werror', *flags, "#{root}/app/wio/src/maix_fs.cxx",
     "#{__dir__}/fatfs_check.cxx", *objs, '-o', "#{dir}/check"
  sh "#{dir}/check", *ARGV
end

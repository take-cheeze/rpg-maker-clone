# frozen_string_literal: true

# Loads mruby-lcf / mruby-rpg2k mrblib files into a CRuby check. With NOFLOAT=1 (or EngineLoader.nofloat = true before
# the first load) it loads the copies a no-Float build (MRB_NO_FLOAT: the Wio and SL6806 firmware) compiles instead:
# each gem's gen_*_nofloat.rb output, with the schema's :double defaults in the codec's 1/1024 units, as the firmware's
# schema gives them (mruby-lcf/src/schema_rom.hxx). A check run both ways proves its fields survive both codecs.
require 'fileutils'
require 'rbconfig'
require 'tmpdir'

module EngineLoader
  ROOT = File.expand_path('../..', __dir__)
  GENERATORS = { 'mruby-lcf' => 'gen_lcf_nofloat.rb', 'mruby-rpg2k' => 'gen_rpg2k_nofloat.rb' }.freeze

  @nofloat = ENV['NOFLOAT'] == '1'
  class << self
    attr_accessor :nofloat

    # Kernel#load of mrblib file `rel` of `gem`, as this run's build compiles it.
    def load(gem, rel)
      Kernel.load(path(gem, rel))
      double_defaults if gem == 'mruby-lcf' && rel == 'schema.rb'
    end

    def path(gem, rel)
      src = File.join(ROOT, gem, 'mrblib', rel)
      return src unless @nofloat && File.read(src, encoding: 'UTF-8').match?(/# FLOAT-(?:CODEC-)?BEGIN\b/)

      out = File.join(scratch, gem, rel)
      FileUtils.mkdir_p(File.dirname(out))
      ok = system(RbConfig.ruby, File.join(ROOT, gem, GENERATORS.fetch(gem)), src, out, err: File::NULL)
      abort "engine_loader: #{GENERATORS.fetch(gem)} failed on #{gem}/#{rel}" unless ok
      out
    end

    def label = @nofloat ? 'no-Float' : 'Float'

    private

    def scratch
      @scratch ||= Dir.mktmpdir('engine_loader').tap { |d| at_exit { FileUtils.rm_rf(d) } }
    end

    # schema.rb spells a :double default as a Float literal; the no-Float firmware gives it as LCF.double_default does.
    def double_defaults
      return unless @nofloat

      seen = {}
      fix = lambda do |v|
        next if seen[v.object_id]

        seen[v.object_id] = true
        case v
        when Hash
          v[:default] = LCF.double_default(v[:default].to_i) if v[:type] == :double && v[:default].is_a?(Float)
          v.each_value(&fix)
        when Array then v.each(&fix)
        end
      end
      LCF::Schema.constants.each { |c| fix.call(LCF::Schema.const_get(c)) }
    end
  end
end

# Window's shared draw rects are built at class-body time, so Rect has to exist before main.rb loads.
Rect = Struct.new(:x, :y, :width, :height) unless defined?(::Rect)

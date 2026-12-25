#!/usr/bin/env ruby
# frozen_string_literal: true

# Runs every WIO_WORLD_STRIP pass (scripts/wio/world_strip.rb), in its chain order, over every engine mrblib file,
# whether or not the build enables it: each script raises when a pattern no longer matches its source, and only a wio
# build runs them otherwise. Each rewritten file must also still parse, and the wio world stripped by each pass that
# deletes methods must not reference one (DELETED_REFS, deleted_refs.rb).

require 'prism'
require 'set'
require 'tmpdir'
require 'open3'
require 'rbconfig'
require 'fileutils'
require_relative 'world_strip'
require_relative '../../tools/rpg2k_debug_tools_config'

ROOT = WioWorldStrip::ROOT
GEMS = WioWorldStrip::PASSES.values.flat_map { |_, gems, _| gems }.uniq

# The wio world has maniac_off.rb in place of these files (scripts/wio/mrbbc_mruby.bash).
MANIAC_RBS = %w[game/maniac.rb game/maniac_regexp.rb scene/battle_maniac.rb scene/map_maniac.rb]
             .map { |f| "#{ROOT}/mruby-rpg2k/mrblib/#{f}" }
MANIAC_OFF_RB = "#{ROOT}/mruby-rpg2k/mrblib_limited/maniac_off.rb"

failures = []
files = 0
deleting = Set.new
Dir.mktmpdir do |tmp|
  GEMS.each do |gem|
    Dir[File.join(ROOT, gem, 'mrblib', '**', '*.rb')].sort.each do |src|
      next if MANIAC_RBS.include?(src)

      files += 1
      rel = src.delete_prefix("#{ROOT}/")
      input = src
      WioWorldStrip.steps(rel, WioWorldStrip::PASSES.keys).each_with_index do |script, i|
        out = File.join(tmp, "#{i}", rel)
        pass = WioWorldStrip::PASSES.find { |_, (name, *)| name == File.basename(script) }.first
        FileUtils.mkdir_p(File.dirname(out))
        _o, err, status = Open3.capture3(RbConfig.ruby, script, input, out)
        unless status.success?
          failures << "#{rel}: #{File.basename(script)} failed: #{err.lines.grep(/Error|expected/).first&.strip || err.strip}"
          break
        end
        errors = Prism.parse_file(out).errors
        unless errors.empty?
          failures << "#{rel}: #{File.basename(script)} output does not parse: #{errors.first.message}"
          break
        end
        deleting << pass unless (WioWorldStrip.defs([input]) - WioWorldStrip.defs([out])).empty?
        input = out
      end
    end
  end

  # Each deleting pass alone: the other passes only remove code, so a pass's own output holds the most references to
  # what it deletes. The world is wio's, with every core gem the world compiles.
  rpg2k = Dir["#{ROOT}/mruby-rpg2k/mrblib/**/*.rb"]
          .reject { |p| MANIAC_RBS.include?(p) || p.end_with?('/map_tts.rb') || Rpg2kDebugToolsConfig::DROPPED_RBS.any? { |r| p.end_with?("/#{r}") } } +
          ["#{ROOT}/mruby-rpg2k/mrblib_limited/map_tts_off.rb", MANIAC_OFF_RB, "#{ROOT}/#{Rpg2kDebugToolsConfig::OFF_RB}"]
  world = (rpg2k + Dir["#{ROOT}/mruby-lcf/mrblib/*.rb"] + Dir["#{ROOT}/mruby-rgss/mrblib/*.rb"]).sort
  waived = Set.new
  deleting.each do |pass|
    mapped = WioWorldStrip.map(world, File.join(tmp, "world-#{pass}"), [pass])
    refs, used = WioDeletedRefs.find(world.zip(mapped), WioWorldStrip.defs(world) - WioWorldStrip.defs(mapped),
                                     root: ROOT)
    failures.concat(refs.map { |r| "#{r} (#{pass} pass)" })
    waived.merge(used)
  end
  WioDeletedRefs::RECEIVER_WAIVERS.each do |name, recvs|
    recvs.each_key do |recv|
      failures << "deleted_refs.rb: RECEIVER_WAIVERS #{name} / #{recv} matches no reference" unless waived.include?([name, recv])
    end
  end
end

# INLINE_AUDIT: strip_inline_helpers.rb copies each deleted method's body into its call site by hand, so check what
# a copy can get wrong: a parameter of the deleted method left unbound in the copy.
load File.join(__dir__, 'strip_inline_helpers.rb')
def bare_names(node, acc = Set.new)
  return acc unless node.is_a?(Prism::Node)

  acc << node.name.to_s if node.is_a?(Prism::LocalVariableReadNode) ||
                           (node.is_a?(Prism::CallNode) && node.receiver.nil? && node.variable_call?)
  node.compact_child_nodes.each { |c| bare_names(c, acc) }
  acc
end
deleted = {}
REWRITES.each do |rel, rw|
  lines = File.readlines(File.join(ROOT, rel))
  rw[:deletions].each do |d|
    start = lines.index { |l| l.chomp == d[:first] }
    m = lines[start, d[:expect_lines]].join.match(/def (?:self\.)?([\w?!=]+)(?:\(([^)]*)\))?/)
    deleted[m[1]] = (m[2] || '').split(',').map { |p| p.strip.sub(/\A[*&]+/, '').sub(/\s*[=:].*\z/m, '') }
  end
end
called = ->(name, text) { text.match?(/(?<![\w@.:])#{Regexp.escape(name)}(?![\w?!])/) }
REWRITES.each do |rel, rw|
  (rw[:substitutions] || []).each do |sub|
    callee = deleted.keys.find { |n| called.call(n, sub[:old]) } or next
    names = bare_names(Prism.parse(sub[:new]).value)
    deleted[callee].each do |param|
      next unless names.include?(param) && !called.call(param, sub[:old])

      failures << "#{rel}: the inlined #{callee} still names its parameter `#{param}`: #{sub[:old].strip}"
    end
  end
end

failures.each { |f| warn "  FAIL #{f}" }
if failures.empty?
  puts "wio strip scripts check: PASS (#{files} mrblib files)"
else
  warn "wio strip scripts check: #{failures.size} failure(s)"
  exit 1
end

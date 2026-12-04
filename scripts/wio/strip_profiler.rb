#!/usr/bin/env ruby
# frozen_string_literal: true

# wio-only build step: unwraps `RGSS::Profiler.section(...) { body }` and
# `RGSS::Profiler.section(...) do ... end` into `(body)` / `begin ... end`.
# On wio, RGSS::Profiler.section is a no-op stub (mruby-rgss/src/profiler.cxx),
# and unwrapping it eliminates both the dotted section symbol literals
# (:"audio.resolve", :"map.transition.*", etc.) and the block/proc overhead.
#
# Raises if any block body contains `break`, `next`, or `redo` (whose target
# would change when unwrapped) or if the rewritten file does not parse.
#
# Usage: ruby strip_profiler.rb <input.rb> <output.rb>

require 'prism'

module WioProfilerStrip
  module_function

  def has_block_jump?(node)
    return false unless node.is_a?(Prism::Node)
    return true if node.is_a?(Prism::BreakNode) || node.is_a?(Prism::NextNode) || node.is_a?(Prism::RedoNode)

    node.compact_child_nodes.any? do |child|
      next false if child.is_a?(Prism::BlockNode) || child.is_a?(Prism::LambdaNode)

      has_block_jump?(child)
    end
  end

  def collect_sections(node, found = [])
    return found unless node.is_a?(Prism::Node)

    if node.is_a?(Prism::CallNode) && node.name == :section &&
       node.receiver&.slice == 'RGSS::Profiler' && node.block.is_a?(Prism::BlockNode)
      found << node
      return found
    end
    node.compact_child_nodes.each { |c| collect_sections(c, found) }
    found
  end

  def strip(source, path = '(source)')
    out = source
    loop do
      tree = Prism.parse(out)
      raise "#{path}: does not parse: #{tree.errors.first.message}" unless tree.errors.empty?

      calls = collect_sections(tree.value)
      break if calls.empty?

      b_src = out.b
      edits = calls.map do |call|
        blk = call.block
        raise "#{path}:#{call.location.start_line}: RGSS::Profiler.section block has break/next/redo" if has_block_jump?(blk.body)
        raise "#{path}:#{call.location.start_line}: RGSS::Profiler.section block has parameters" if blk.parameters

        body_text = blk.body ? b_src.byteslice(blk.body.location.start_offset, blk.body.location.length) : 'nil'.b
        replacement = if blk.opening == '{' && !body_text.include?("\n".b)
                        "(#{body_text})".b
                      else
                        "begin\n#{body_text}\nend".b
                      end
        [call.location.start_offset, call.location.end_offset, replacement]
      end

      edits.sort_by! { |s, _, _| -s }
      edits.each do |s, e, rep|
        b_src[s...e] = rep
      end
      out = b_src.force_encoding(source.encoding)
    end

    check = Prism.parse(out)
    raise "#{path}: output does not parse: #{check.errors.first.message}" unless check.errors.empty?

    out
  end
end

if __FILE__ == $PROGRAM_NAME
  in_path, out_path = ARGV
  raise ArgumentError, "usage: #{$PROGRAM_NAME} <input.rb> <output.rb>" unless in_path && out_path

  File.write(out_path, WioProfilerStrip.strip(File.read(in_path), in_path))
end

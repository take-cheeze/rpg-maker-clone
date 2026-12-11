#!/usr/bin/env ruby
# frozen_string_literal: true

# schema.rb's Hashes as engine_rom_schema_driver.cpp prints the ROM tables: "node key value" lines in node order, a
# nested Hash as its handle.
require_relative '../../../mruby-lcf/gen_schema_rom'

root = File.expand_path('../../..', __dir__)
constants = SchemaRom.load_schema(File.join(root, 'mruby-lcf/mrblib/schema.rb'), File.join(root, 'mruby-lcf/mrblib/lcf.rb'))
encoder = SchemaRom::Encoder.new.encode(constants)
# each `elements:` lambda's Hash as the encoder numbered it (a second call would make another Hash)
lambdas = encoder.instance_variable_get(:@resolved)
hashes = {}
walk = lambda do |obj|
  case obj
  when Proc then walk.call(lambdas.fetch(obj.object_id))
  when Array then obj.each { |x| walk.call(x) }
  when Hash
    id = encoder.node(obj)
    next if hashes[id]

    hashes[id] = obj
    obj.each_value { |v| walk.call(v) }
  end
end
constants.each_value { |v| walk.call(v) }
text = lambda do |v|
  case v
  when nil then 'nil'
  when true, false, Integer then v.to_s
  when Symbol then ":#{v}"
  when Float then format('f%.9g', v)
  when String then "s#{v.b.unpack1('H*')}"
  when Array then "[#{v.map { |x| "#{text.call(x)}," }.join}]"
  when Proc then text.call(lambdas.fetch(v.object_id))
  when Hash then (-(encoder.node(v) + 1)).to_s
  end
end
hashes.keys.sort.each do |id|
  hashes[id].each { |k, v| puts "#{id} #{text.call(k)} #{text.call(v)}" }
end

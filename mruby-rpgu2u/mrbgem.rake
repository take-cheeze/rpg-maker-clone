MRuby::Gem::Specification.new('mruby-rpgu2u') do |spec|
  spec.license = 'MIT'
  spec.author = 'take-cheeze'
  spec.summary = 'RPG Maker U2U data layer'

  # U2u::Project#read / .project? use File. The data layer is pure
  # Array/Hash/String logic over the project's JSON files, with a small
  # recursive-descent parser (json.rb) since mruby ships no JSON reader and
  # this gem must not depend on the onigmo regexp engine (excluded from the
  # single-format builds; see build_config.rb). runtime.rb draws through
  # RGSS::Bitmap/Sprite/Viewport like every other maker gem.
  add_dependency 'mruby-io'
  # String#% in MapInfos.filename ("P2dMap%03d.json"): mruby-core String has
  # no % operator -- it lives in mruby-sprintf, which build_config.rb's
  # shared list already loads for the game build but the per-gem `rake test`
  # binary does not have (the same trap AGENTS.md documents for Array#-,
  # which mruby-mvjs hit).
  add_dependency 'mruby-sprintf'
  # Integer#odd?/#even? in the autotile kind branches (a1_block/a4_quarters):
  # mruby-core Integer lacks them -- they live in mruby-numeric-ext, which
  # build_config.rb's shared list already loads for the game build but the
  # per-gem `rake test` binary does not have (same trap as String#% above).
  add_dependency 'mruby-numeric-ext'
  add_dependency 'mruby-rgss'

  # Load order: json.rb defines U2u::JSON (the only parser the data classes
  # below build on); data.rb's Project/MapInfos/System/P2dMap/Tileset classes
  # depend on it; runtime.rb's RPGU2U boot class depends on all of the above
  # plus mruby-rgss's shared RGSS namespace.
  spec.rbfiles = %w[json data runtime].map { |name| "#{dir}/mrblib/#{name}.rb" }
end

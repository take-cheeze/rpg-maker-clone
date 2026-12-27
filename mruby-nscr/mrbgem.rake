MRuby::Gem::Specification.new('mruby-nscr') do |spec|
  spec.license = 'MIT'
  spec.author = 'take-cheeze'
  spec.summary = 'NScripter visual-novel script interpreter and runtime'

  add_dependency 'mruby-io'
  add_dependency 'mruby-dir'
  add_dependency 'mruby-struct'
  add_dependency 'mruby-random'
  add_dependency 'mruby-string-ext'
  # LCF.cp932_to_utf8: scripts and archive names are Shift_JIS.
  add_dependency 'mruby-lcf'
  add_dependency 'mruby-rgss'

  # nscr.rb defines the NScr module the others reopen; runtime.rb's NScripter
  # boot class uses all of them.
  spec.rbfiles = %w[nscr archive fonts save plugin interpreter ponscripter lua runtime sound draw menu].map { |name| "#{dir}/mrblib/#{name}.rb" }
end

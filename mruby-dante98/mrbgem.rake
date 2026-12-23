MRuby::Gem::Specification.new('mruby-dante98') do |spec|
  spec.license = 'MIT'
  spec.author = 'take-cheeze'
  spec.summary = 'RPG Tsukuru Dante98 / Dante98 II on RGSS, by the OpenDT engines'

  # Links OpenDT (cmake/opendt.cmake).
  add_dependency 'mruby-fiber'
  add_dependency 'mruby-exit'
  add_dependency 'mruby-rgss'
end

MRuby::Gem::Specification.new('mruby-renpy') do |spec|
  spec.license = 'MIT'
  spec.author = 'take-cheeze'
  spec.summary = 'Ren\'Py visual-novel data layer and runtime shell'

  # Renpy::Project#read / .project? use File. The script parser is pure
  # Array/Hash/String logic over the project's .rpy text files; runtime.rb
  # draws through RGSS::Bitmap/Sprite/Viewport/Window like every other maker
  # gem.
  add_dependency 'mruby-io'
  add_dependency 'mruby-rgss'
  # Enumerable#each_slice (Archive's pickle dict reader); without it the
  # per-gem test binary has no such method.
  add_dependency 'mruby-enum-ext'
  # String#start_with? (statement classification, Expr name lookup).
  add_dependency 'mruby-string-ext'

  # Load order: script.rb defines Renpy::Project / Renpy::Script and
  # Renpy::Error (the only layer runtime.rb below builds on); expr.rb's
  # Renpy::ExprError subclasses Error; archive.rb adds Renpy::Archive, which
  # Project opens at load; runtime.rb's RenpyVN boot class depends on all of
  # the above plus mruby-rgss's shared RGSS namespace.
  spec.rbfiles = %w[script expr archive runtime].map { |name| "#{dir}/mrblib/#{name}.rb" }
end

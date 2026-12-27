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
  # Integer#zero?, String#start_with?/end_with? and Array#rindex (the pickle
  # reader, the .rpyc translator, statement classification, Expr lookup).
  add_dependency 'mruby-numeric-ext'
  add_dependency 'mruby-string-ext'
  add_dependency 'mruby-array-ext'
  add_dependency 'mruby-hash-ext'
  # Math.cos for the ATL ease warpers (atl.rb).
  add_dependency 'mruby-math'
  # Kernel#rand for renpy.random.randint/choice/random in Renpy::Expr.
  add_dependency 'mruby-random'
  # Kernel#format for float specs in str.format, % and f-strings.
  add_dependency 'mruby-sprintf'
  # Fiber: lazy generators and python blocks that wait for the player
  # (Renpy::PyGen, Renpy::PyTask).
  add_dependency 'mruby-fiber'
  # Time.now for datetime.date.today() / datetime.now() and time.time()
  # (pylib.rb).
  add_dependency 'mruby-time'

  # Load order: script.rb defines Renpy::Project / Renpy::Script and
  # Renpy::Error (the only layer runtime.rb below builds on); atl.rb's
  # Renpy::ATL parses and plays the transform blocks Script collects; expr.rb's
  # Renpy::ExprError subclasses Error; archive.rb adds Renpy::Archive and the
  # pickle reader, which Project opens at load; rpyc.rb's Renpy::Compiled
  # turns .rpyc ASTs into Script's statements; runtime.rb's RenpyVN boot
  # class depends on all of the above plus mruby-rgss's shared RGSS
  # namespace; transition.rb reopens its PlayScene for the move, wipe and
  # slide transitions, screen.rb its PlayScene for the screen language,
  # style.rb its ScreenView for styles and gui.* and controls.rb for
  # rollback, history, skip and auto-forward; audio.rb maps the audio
  # statements and calls onto RGSS::Audio; image.rb adds image attributes,
  # layered and ATL images to Renpy and PlayScene; pylib.rb adds the Python
  # modules (re, datetime, os) and Ren'Py base classes Expr and screens use.
  # native_py.rb routes python blocks to Renpy::NativePy when it is built
  # and switched on (below).
  spec.rbfiles = %w[script atl stage expr archive rpyc runtime transition screen style controls channel audio image layer statement pylib stdlib saves gallery drag model displayable native_py].map { |name| "#{dir}/mrblib/#{name}.rb" }

  # RENPY_NATIVE_PY=1 (CMake -DRENPY_NATIVE_PY=ON) builds Renpy::NativePy:
  # nfcxx's nfcast-py engine and native/nfcast_py_binding.cxx. Without it the
  # gem has no native code.
  if ENV['RENPY_NATIVE_PY'] == '1'
    py_dir = File.expand_path('../3rd/nfcxx/lib/ast/py', dir)
    cxx.include_paths << py_dir
    sources = Dir["#{py_dir}/*.cpp"].sort + ["#{dir}/native/nfcast_py_binding.cxx"]
    sources.each do |src|
      obj = objfile("#{build_dir}/native/#{File.basename(src, '.*')}")
      file obj => [src, "#{py_dir}/nfcast_py.hpp", "#{py_dir}/nfcast_py_impl.hpp", __FILE__] do |t|
        cxx.run t.name, src
      end
      objs << obj
    end
  end
end

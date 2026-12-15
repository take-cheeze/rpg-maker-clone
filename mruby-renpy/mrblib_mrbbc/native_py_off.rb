# The mrbbc build has no Renpy::NativePy (native_py.rb's engine): every python block runs on the Ruby interpreter.
class RenpyVN
  class PlayScene
    def native_py_task(_lines, _ruby_task)
      nil
    end
  end
end

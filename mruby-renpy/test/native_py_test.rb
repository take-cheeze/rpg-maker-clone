# Renpy::NativePy (nfcxx's nfcast-py) and the store bridge in native_py.rb.
# The class exists only in a build with RENPY_NATIVE_PY=1, so without it
# there is nothing to test here.

if Renpy.const_defined?(:NativePy)
  class NativePyTestSized
    attr_reader :size

    def initialize(size)
      @size = size
    end
  end

  class NativePyTestTask
    attr_reader :assigned

    def initialize(ran)
      @ran = ran
      @assigned = []
    end

    def resume(_value = nil)
      @ran.push(:ruby)
      false
    end
  end

  assert "Renpy::NativePy runs a block and converts values both ways" do
    py = Renpy::NativePy.new
    assert_equal [:done, nil], py.exec("a = [1, 2.5, 'x', None, True, (3, 4), {'k': [5]}]\n")
    assert_equal [1, 2.5, "x", nil, true, [3, 4], { "k" => [5] }], py["a"]
    py["b"] = { "n" => [1, "two", 3.0, false, nil], :sym => "v" }
    assert_equal [:done, 8.0], py.eval("b['n'][0] + len(b['n'][1]) + b['n'][2] + len(b['sym'])")
    assert_true py.key?("b")
    py.delete("b")
    assert_false py.key?("b")
  end

  assert "Renpy::NativePy keeps ints past 32 bits exact" do
    py = Renpy::NativePy.new
    assert_equal [:done, 1099511627776], py.eval("2 ** 40")
    assert_equal [:done, -9223372036854775807], py.eval("-(2 ** 62) - (2 ** 62 - 1)")
    py["big"] = 4294967296
    assert_equal [:done, 4294967297], py.eval("big + 1")
  end

  assert "Renpy::NativePy reports an error with its traceback" do
    py = Renpy::NativePy.new
    r = py.exec("def f(n):\n    return n // 0\nf(1)\n", "<t>")
    assert_equal :error, r[0]
    assert_equal "ZeroDivisionError", r[1]
    assert_equal 2, r[3].size
    assert_true r[3][1].include?("in f")
    r = py.exec("x = (1,\n")
    assert_equal [:error, "SyntaxError"], r[0, 2]
  end

  assert "Renpy::NativePy host objects: attributes, calls and suspension" do
    py = Renpy::NativePy.new
    obj = Object.new
    calls = []
    py.host = lambda do |op, o, x, y|
      raise "not the object" unless o.equal?(obj)
      case op
      when :getattr then x == "name" ? "Eileen" : Renpy::NativePy::NO_ATTR
      when :setattr then Renpy::NativePy::NO_ATTR
      else
        calls.push([x, y])
        x[0] == "wait" ? Renpy::NativePy::SUSPEND : x.size
      end
    end
    py["e"] = obj
    src = "same = e is e\nn = e(1, k=2)\ngot = e('wait')\ntry:\n    e.age = 3\nexcept AttributeError:\n    ro = True\nname = e.name\n"
    assert_equal [:suspended], py.exec(src)
    assert_true py.suspended?
    assert_equal [:done, nil], py.resume("answer")
    assert_equal [[1], { "k" => 2 }], calls[0]
    assert_equal "answer", py["got"]
    assert_equal "Eileen", py["name"]
    assert_true py["same"]
    assert_true py["ro"]
    assert_true py["e"].equal?(obj)
  end

  assert "Renpy::NativePy: a Ruby error in the host proc is a Python RuntimeError" do
    py = Renpy::NativePy.new
    py.host = lambda { |_op, _o, _x, _y| raise ArgumentError, "bad call" }
    py["f"] = Object.new
    assert_equal [:done, nil], py.exec("try:\n    f()\nexcept RuntimeError as e:\n    msg = str(e)\n")
    assert_equal "ArgumentError: bad call", py["msg"]
  end

  assert "Renpy::NativePy abandon runs finally blocks; throw raises at the wait" do
    py = Renpy::NativePy.new
    py.host = lambda { |_op, _o, _x, _y| Renpy::NativePy::SUSPEND }
    py["pause"] = Object.new
    src = "log = []\ntry:\n    pause()\nexcept ValueError as e:\n    log.append(str(e))\n    pause()\nfinally:\n    log.append('fin')\n"
    assert_equal [:suspended], py.exec(src)
    assert_equal [:suspended], py.throw("ValueError", "boom")
    assert_true py.abandon
    assert_false py.suspended?
    assert_equal ["boom", "fin"], py["log"]
  end

  assert "Renpy::NativePy keeps Ruby objects Python holds across both collectors" do
    py = Renpy::NativePy.new
    py.host = lambda { |_op, o, _x, _y| o.size }
    py.exec("held = []\n")
    py["tmp"] = NativePyTestSized.new(7)
    py.exec("held.append(tmp)\ndel tmp\n")
    GC.start
    py.collect
    GC.start
    assert_equal [:done, 7], py.eval("held[0]()")
    py.exec("held = None\n")
    py.collect
  end

  assert "Renpy::NativeTask mirrors the store and reaches dotted names" do
    store = { "x" => 1, "persistent.seen" => true, "words" => ["a"] }
    engine = Renpy::NativeEngine.new(store)
    lines = [[4, "x += 1"], [4, "if persistent.seen:"], [8, "persistent.seen = False"],
             [4, "import math"],
             [4, "words.append(str(math.floor(2.5)))"], [4, "store.z = 'set'"], [4, "def f(): pass"]]
    task = Renpy::NativeTask.new(engine, lines, lambda { raise "no fallback expected" })
    assert_false task.resume
    assert_equal 2, store["x"]
    assert_false store["persistent.seen"]
    assert_equal ["a", "2"], store["words"]
    assert_equal "set", store["z"]
    assert_false store.key?("f")
    %w[x words persistent.seen z].each { |n| assert_true task.assigned.include?(n) }
  end

  assert "Renpy::NativeTask falls back to the Ruby interpreter on a SyntaxError" do
    engine = Renpy::NativeEngine.new({})
    ran = []
    task = Renpy::NativeTask.new(engine, [[0, "x = (1,"]], lambda { NativePyTestTask.new(ran) })
    assert_false task.resume
    assert_equal [:ruby], ran
  end
end

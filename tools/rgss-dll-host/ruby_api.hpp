// Ruby's C API (1.9's, or 1.8's for RGSS1 and RGSS2) for extension DLLs
// running in rgss-dll-emu. The interpreter
// is the engine, in another process: objects are mirrored in guest memory with
// MRI's 32-bit layout, because an extension's macros (RSTRING_PTR, FIX2INT,
// DATA_PTR, ...) read them directly, and everything else is asked of the engine
// over the protocol (protocol.hpp).
//
// Strings, arrays and floats cross by value: a mirror is a copy. Every other
// object is a reference to the engine's, which stays alive for good. Mirrors
// are never freed.
#pragma once
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <vector>

#include "../dynrpg-emu/machine.hpp"
#include "../dynrpg-emu/runtime.hpp"
#include "protocol.hpp"

using VALUE = uint32_t;

// A Ruby exception on its way out of guest code; `value` is its token.
struct RubyRaise {
  std::string value;
};

// The engine's side: sends a `Q` line and returns the answer's token.
struct Peer {
  virtual std::string ask(const std::string& line) = 0;
  virtual ~Peer() = default;
};

class Ruby {
 public:
  static constexpr VALUE Qfalse = 0, Qtrue = 2, Qnil = 4, Qundef = 6;
  // Where a script finds "RGSS301.dll": its Ruby functions at their offsets.
  static constexpr uint32_t RGSS_BASE = 0x60000000, RGSS_SIZE = 0x100000;

  Ruby(Machine& machine, Runtime& runtime, Peer& peer)
      : m(machine), runtime_(runtime), peer_(peer) {
    add_api();
    map_rgss();
  }

  // Ruby 1.8's object layout, for RGSS1 and RGSS2, in place of 1.9's. Every
  // DLL in one host has to agree, since they share the objects.
  void use_ruby18(bool on) {
    if (on == ruby18_)
      return;
    if (mirrored_ || chosen_)
      throw GuestError("Ruby 1.8 and 1.9 DLLs cannot share a host");
    ruby18_ = on;
    T_NIL = 1, T_OBJECT = 2, T_CLASS = 3, T_MODULE = 5, T_FLOAT = 6;
    T_STRING = 7, T_ARRAY = 9, T_FIXNUM = 10, T_HASH = 11, T_BIGNUM = 13;
    T_TRUE = 0x20, T_FALSE = 0x21, T_DATA = 0x22, T_SYMBOL = 0x24;
    T_MASK = 0x3f;
  }
  // Called with what names the Ruby in use: "msvcrt-ruby18", "RGSS102E", ...
  void choose(const std::string& name) {
    const std::string key = dll_key(name);
    const bool rgss = key.compare(0, 4, "rgss") == 0;
    if (!rgss && key.find("ruby") == std::string::npos)
      return;
    use_ruby18(rgss ? key[4] == '1' || key[4] == '2'
                    : key.find("ruby18") != std::string::npos);
    chosen_ = true;
  }

  // The address for an import of the Ruby DLL, or 0 if it is not Ruby's.
  uint32_t resolve(const std::string& name) {
    auto known = resolved_.find(name);
    if (known != resolved_.end())
      return known->second;
    uint32_t at = 0;
    auto it = api_.find(name);
    if (it != api_.end()) {
      at = m.trap(it->second);
    } else if (name == "ruby_errinfo") {
      at = errinfo_cell_ = m.alloc(4);
      m.w32(at, errinfo_);
    } else if (name.size() > 4 && name.compare(0, 3, "rb_") == 0 &&
               strchr("cme", name[3]) && name[4] >= 'A' && name[4] <= 'Z') {
      at = m.alloc(4);  // a class variable such as rb_cObject, bound on load
      m.w32(at, Qnil);
      unbound_.emplace_back(name, at);
    }
    if (at)
      resolved_[name] = at;
    return at;
  }

  // Before an extension's Init runs.
  void bind_globals() {
    for (const auto& global : unbound_)
      m.w32(global.second,
            decode(peer_.ask("path " + to_hex(constant_of(global.first)))));
    unbound_.clear();
  }

  // Calls the C function behind a method the extension defined. `changed`
  // gets "index token" for each string or array argument it altered.
  VALUE invoke(uint32_t function,
               int argc,
               VALUE self,
               VALUE block,
               const std::vector<VALUE>& args,
               std::vector<std::string>* changed) {
    std::vector<std::string> before;
    for (VALUE arg : args)
      before.push_back(by_value(arg) ? encode(arg) : "");
    struct Block {
      std::vector<VALUE>& blocks;
      ~Block() { blocks.pop_back(); }
    } pushed{blocks_};
    blocks_.push_back(block);
    VALUE result;
    if (argc == -1) {
      const uint32_t argv = m.alloc(4 * args.size() + 4);
      for (size_t i = 0; i < args.size(); ++i)
        m.w32(argv + 4 * i, args[i]);
      result = m.call(function, {uint32_t(args.size()), argv, self});
    } else if (argc == -2) {
      result = m.call(function, {self, new_array(args)});
    } else {
      if (int(args.size()) != argc)
        raise("ArgumentError", "wrong number of arguments (" +
                                   std::to_string(args.size()) + " for " +
                                   std::to_string(argc) + ")");
      std::vector<uint32_t> all = {self};
      all.insert(all.end(), args.begin(), args.end());
      result = m.call(function, all);
    }
    if (changed)
      for (size_t i = 0; i < args.size(); ++i)
        if (!before[i].empty() && encode(args[i]) != before[i])
          changed->push_back(std::to_string(i) + " " + encode(args[i]));
    return result;
  }

  // Runs the C block `index` (see block_of) with what was yielded to it.
  VALUE run_block(size_t index, VALUE yielded) {
    if (index >= c_blocks_.size())
      throw GuestError("no such block");
    return m.call(c_blocks_[index].first, {yielded, c_blocks_[index].second});
  }

  // ---- values on the wire (protocol.hpp) ----

  std::string encode(VALUE v) {
    if (v & 1)
      return "i" + std::to_string(int32_t(v) >> 1);
    if (v == Qnil)
      return "n";
    if (v == Qtrue)
      return "t";
    if (v == Qfalse)
      return "f";
    if (v == Qundef)
      return "u";
    if ((v & 0xff) == SYMBOL_FLAG)
      return "y" + to_hex(name_of(v >> 8));
    auto big = bigs_.find(v);
    if (big != bigs_.end())
      return "i" + big->second;
    auto id = ids_.find(v);
    if (id != ids_.end())
      return "o" + std::to_string(id->second);
    const int type = type_of(v);
    if (type == T_STRING)
      return "s" + to_hex(string_of(v));
    if (type == T_FLOAT)
      return "d" + to_hex(m.bytes(v + 8, 8));
    if (type == T_ARRAY) {
      const std::vector<VALUE> items = items_of(v);
      std::string out = "a" + std::to_string(items.size());
      for (VALUE item : items)
        out += " " + encode(item);
      return out;
    }
    throw GuestError("a VALUE that is no object");
  }

  // Reads one value from `words` at `at`, moving past it.
  VALUE decode(const std::vector<std::string>& words, size_t& at) {
    if (at >= words.size())
      throw GuestError("truncated value");
    const std::string& word = words[at++];
    const std::string rest = word.substr(1);
    switch (word[0]) {
      case 'n':
        return Qnil;
      case 't':
        return Qtrue;
      case 'f':
        return Qfalse;
      case 'u':
        return Qundef;
      case 'i':
        return integer(rest);
      case 'd': {
        double value = 0;
        const std::string raw = from_hex(rest);
        if (raw.size() == 8)
          memcpy(&value, raw.data(), 8);
        return new_float(value);
      }
      case 's':
        return new_string(from_hex(rest));
      case 'y':
        return symbol(from_hex(rest));
      case 'a': {
        std::vector<VALUE> items(strtoul(rest.c_str(), nullptr, 10) & 0xfffff);
        for (VALUE& item : items)
          item = decode(words, at);
        return new_array(items);
      }
      case 'o': {
        // o<id>:<kind>:<class id>
        unsigned id = 0, klass = 0;
        char kind = 'o';
        sscanf(rest.c_str(), "%u:%c:%u", &id, &kind, &klass);
        return object(id, kind, klass);
      }
    }
    throw GuestError("malformed value");
  }

  VALUE decode(const std::string& text) {
    size_t at = 0;
    return decode(split(text), at);
  }

  static std::vector<std::string> split(const std::string& line) {
    return split_on(line, ' ');
  }
  static std::vector<std::string> split_on(const std::string& line, char by) {
    std::vector<std::string> words;
    for (size_t begin = 0; begin < line.size();) {
      size_t end = line.find(by, begin);
      if (end == std::string::npos)
        end = line.size();
      if (end > begin)
        words.push_back(line.substr(begin, end - begin));
      begin = end + 1;
    }
    return words;
  }

  // The mirror of any engine value, for a script's `object_id * 2`.
  bool known(VALUE v) {
    return (v & 1) || v == Qnil || v == Qtrue || v == Qfalse ||
           (v & 0xff) == SYMBOL_FLAG || bigs_.count(v) || ids_.count(v) ||
           values_.count(v);
  }

 private:
  // Type tags and flags of the Ruby the extensions were built for: 1.9's
  // (RGSS3) unless use_ruby18() said otherwise.
  int T_OBJECT = 1, T_CLASS = 2, T_MODULE = 3, T_FLOAT = 4, T_STRING = 5;
  int T_ARRAY = 7, T_HASH = 8, T_BIGNUM = 10, T_DATA = 12, T_NIL = 17;
  int T_TRUE = 18, T_FALSE = 19, T_SYMBOL = 20, T_FIXNUM = 21;
  uint32_t T_MASK = 0x1f;
  // 1.9 keeps short strings and arrays inside the object; 1.8 never does.
  bool ruby18_ = false, mirrored_ = false;
  static constexpr uint32_t SYMBOL_FLAG = 0x0e;
  static constexpr uint32_t STRING_NOEMBED = 1 << 13, ARRAY_EMBED = 1 << 13;
  bool separate_string(uint32_t flags) const {
    return ruby18_ || (flags & STRING_NOEMBED);
  }
  bool embedded_array(uint32_t flags) const {
    return !ruby18_ && (flags & ARRAY_EMBED);
  }
  static constexpr uint32_t FIRST_ID = 1000;

  // ---- mirrors ----

  int type_of(VALUE v) {
    if (v & 1)
      return T_FIXNUM;
    if (v == Qnil)
      return T_NIL;
    if (v == Qtrue)
      return T_TRUE;
    if (v == Qfalse)
      return T_FALSE;
    if ((v & 0xff) == SYMBOL_FLAG)
      return T_SYMBOL;
    return m.r32(v) & T_MASK;
  }
  bool by_value(VALUE v) {
    if (!values_.count(v))
      return false;
    const int type = type_of(v);
    return type == T_STRING || type == T_ARRAY;
  }

  VALUE basic(uint32_t size, uint32_t flags, VALUE klass) {
    const VALUE v = m.alloc(size < 24 ? 24 : size);
    mirrored_ = true;
    m.w32(v, flags);
    m.w32(v + 4, klass);
    return v;
  }
  VALUE core_class(const char* name) {
    VALUE& klass = core_[name];
    if (!klass)
      klass = decode(peer_.ask(std::string("path ") + to_hex(name)));
    return klass;
  }

  // RString, always with a separate buffer: {flags, klass, len, ptr, capa}.
  VALUE new_string(const std::string& bytes) {
    const VALUE v = basic(24, T_STRING | (ruby18_ ? 0 : STRING_NOEMBED),
                          core_class("String"));
    const uint32_t capa = bytes.size() < 15 ? 15 : bytes.size();
    const uint32_t buffer = m.alloc(capa + 1);
    m.write(buffer, bytes.data(), bytes.size());
    m.w32(v + 8, bytes.size());
    m.w32(v + 12, buffer);
    m.w32(v + 16, capa);
    values_.insert(v);
    return v;
  }
  std::string string_of(VALUE v) {
    if (type_of(v) != T_STRING)
      raise("TypeError", "not a String");
    const uint32_t flags = m.r32(v);
    if (separate_string(flags))
      return m.bytes(m.r32(v + 12), m.r32(v + 8) & 0xffffff);
    return m.bytes(v + 8, (flags >> 14) & 31);
  }
  void set_string(VALUE v, const std::string& bytes) {
    if (bytes.size() > m.r32(v + 16) || !separate_string(m.r32(v))) {
      const uint32_t capa = bytes.size() * 2 + 15;
      if (!ruby18_)
        m.w32(v, (m.r32(v) & ~(31u << 14)) | STRING_NOEMBED);
      m.w32(v + 12, m.alloc(capa + 1));
      m.w32(v + 16, capa);
    }
    m.write(m.r32(v + 12), (bytes + '\0').data(), bytes.size() + 1);
    m.w32(v + 8, bytes.size());
  }

  // RArray, never embedded: {flags, klass, len, capa, ptr}.
  VALUE new_array(const std::vector<VALUE>& items) {
    const VALUE v = basic(24, T_ARRAY, core_class("Array"));
    values_.insert(v);
    set_items(v, items);
    return v;
  }
  std::vector<VALUE> items_of(VALUE v) {
    if (type_of(v) != T_ARRAY)
      raise("TypeError", "not an Array");
    const uint32_t flags = m.r32(v);
    const bool embedded = embedded_array(flags);
    const uint32_t count =
        embedded ? (flags >> 15) & 3 : m.r32(v + 8) & 0xfffff;
    const uint32_t at = embedded ? v + 8 : m.r32(v + 16);
    std::vector<VALUE> items(count);
    for (uint32_t i = 0; i < count; ++i)
      items[i] = m.r32(at + 4 * i);
    return items;
  }
  void set_items(VALUE v, const std::vector<VALUE>& items) {
    const bool embedded = embedded_array(m.r32(v));
    if (embedded || !m.r32(v + 16) || items.size() > m.r32(v + 12)) {
      const uint32_t capa = items.size() * 2 + 4;
      if (!ruby18_)
        m.w32(v, m.r32(v) & ~(ARRAY_EMBED | (3u << 15)));
      m.w32(v + 12, capa);
      m.w32(v + 16, m.alloc(4 * capa));
    }
    for (size_t i = 0; i < items.size(); ++i)
      m.w32(m.r32(v + 16) + 4 * i, items[i]);
    m.w32(v + 8, items.size());
  }

  VALUE new_float(double value) {
    const VALUE v = basic(24, T_FLOAT, core_class("Float"));
    m.write(v + 8, &value, 8);
    values_.insert(v);
    return v;
  }

  // An integer of any size, from decimal digits.
  VALUE integer(const std::string& digits) {
    char* end;
    const long long value = strtoll(digits.c_str(), &end, 10);
    if (!*end && digits.size() < 12 && value >= -(1 << 30) && value < (1 << 30))
      return (uint32_t(value) << 1) | 1;
    const VALUE v = basic(24, T_BIGNUM, core_class("Integer"));
    bigs_[v] = digits;
    return v;
  }
  VALUE integer(long long value) { return integer(std::to_string(value)); }
  long long to_integer(VALUE v) {
    if (v & 1)
      return int32_t(v) >> 1;
    auto big = bigs_.find(v);
    if (big != bigs_.end())
      return strtoll(big->second.c_str(), nullptr, 10);
    if (type_of(v) == T_FLOAT)
      return (long long)to_double(v);
    if (v == Qnil || v == Qtrue || v == Qfalse)
      raise("TypeError", "no implicit conversion to Integer");
    return to_integer(call(v, "to_i"));
  }
  double to_double(VALUE v) {
    if (!(v & 1) && !bigs_.count(v) && type_of(v) == T_FLOAT) {
      double value;
      m.read(v + 8, &value, 8);
      return value;
    }
    if (v == Qnil || v == Qtrue || v == Qfalse || type_of(v) == T_STRING)
      raise("TypeError", "can't convert into Float");
    if ((v & 1) || bigs_.count(v))
      return double(to_integer(v));
    return to_double(call(v, "to_f"));
  }

  // The mirror of the engine's object `id`.
  VALUE object(unsigned id, char kind, unsigned klass) {
    VALUE& v = objects_[id];
    if (v)
      return v;
    const uint32_t type = kind == 'c'   ? T_CLASS
                          : kind == 'm' ? T_MODULE
                          : kind == 'h' ? T_HASH
                                        : T_OBJECT;
    // Taken first: making the class's mirror may move `v`.
    const VALUE of = kind == 'o' || kind == 'h' ? object(klass, 'c', 0) : 0;
    const VALUE made = basic(24, type, of);
    objects_[id] = made;
    ids_[made] = id;
    return made;
  }

  // ---- symbols ----

  uint32_t intern(const std::string& name) {
    if (name.size() == 1 && !isalnum(uint8_t(name[0])) && name[0] != '_')
      return uint8_t(name[0]);  // operators are their character, as in MRI
    auto it = symbols_.find(name);
    if (it != symbols_.end())
      return it->second;
    names_.push_back(name);
    return symbols_[name] = FIRST_ID + names_.size() - 1;
  }
  std::string name_of(uint32_t id) {
    if (id < 256)
      return std::string(1, char(id));
    if (id < FIRST_ID || id - FIRST_ID >= names_.size())
      throw GuestError("an ID that was never interned");
    return names_[id - FIRST_ID];
  }
  VALUE symbol(const std::string& name) {
    return (intern(name) << 8) | SYMBOL_FLAG;
  }
  // A method or variable name given as a Symbol or a String.
  std::string name_from(VALUE v) {
    return (v & 0xff) == SYMBOL_FLAG && !(v & 1) ? name_of(v >> 8)
                                                 : string_of(v);
  }

  // ---- the engine ----

  VALUE ask(const std::string& line) { return decode(peer_.ask(line)); }
  VALUE call(VALUE receiver,
             const std::string& method,
             const std::vector<VALUE>& args = {},
             VALUE block = Qnil) {
    std::string line =
        "call " + encode(receiver) + " " + to_hex(method) + " " + encode(block);
    for (VALUE arg : args)
      line += " " + encode(arg);
    return ask(line);
  }
  [[noreturn]] void raise(const char* klass, const std::string& message) {
    throw RubyRaise{
        encode(call(core_class(klass), "new", {new_string(message)}))};
  }
  bool truthy(VALUE v) { return v != Qnil && v != Qfalse; }

  // rb_cObject -> "Object"
  static std::string constant_of(const std::string& global) {
    static const std::map<std::string, std::string> renamed = {
        {"rb_cFixnum", "Integer"},
        {"rb_cBignum", "Integer"},
        {"rb_cData", "Object"},
        {"rb_eArgError", "ArgumentError"},
        {"rb_eNotImpError", "NotImplementedError"},
        {"rb_eNoMemError", "NoMemoryError"},
        {"rb_eZeroDivError", "ZeroDivisionError"},
        {"rb_eSysStackError", "SystemStackError"},
        {"rb_eSignal", "SignalException"},
        {"rb_eFatal", "Exception"},
    };
    auto it = renamed.find(global);
    return it != renamed.end() ? it->second : global.substr(4);
  }

  std::vector<VALUE> argv(uint32_t count, uint32_t at) {
    std::vector<VALUE> args(count & 0xffff);
    for (size_t i = 0; i < args.size(); ++i)
      args[i] = m.r32(at + 4 * i);
    return args;
  }
  // Arguments `from` onward of a variadic call.
  std::vector<VALUE> rest(Frame& f, int from, uint32_t count) {
    std::vector<VALUE> args(count & 0xffff);
    for (size_t i = 0; i < args.size(); ++i)
      args[i] = f.arg(from + i);
    return args;
  }
  std::string format(Frame& f, int index) {
    return runtime_.format(f.arg(index), f.reg(ESP) + 4 + 4 * (index + 1));
  }

  using Call = std::function<uint32_t(Frame&)>;
  void api(const std::string& name, Call call) {
    Trap trap;
    trap.name = name;
    trap.call = std::move(call);
    api_[name] = std::move(trap);
  }
  void real(const std::string& name, std::function<double(Frame&)> call) {
    Trap trap;
    trap.name = name;
    trap.real = std::move(call);
    api_[name] = std::move(trap);
  }
  void same(const std::string& name, const std::string& as) {
    api_[name] = api_.at(as);
    api_[name].name = name;
  }

  VALUE define_class(VALUE outer, const std::string& name, VALUE super) {
    return ask("class " + encode(outer) + " " + to_hex(name) + " " +
               encode(super));
  }
  VALUE define_module(VALUE outer, const std::string& name) {
    return ask("module " + encode(outer) + " " + to_hex(name));
  }
  void define(VALUE klass, char kind, Frame& f, int name_at) {
    ask(std::string("def ") + encode(klass) + " " + kind + " " +
        to_hex(m.cstr(f.arg(name_at))) + " " +
        std::to_string(f.arg(name_at + 1)) + " " +
        std::to_string(int32_t(f.arg(name_at + 2))));
  }

  uint32_t scan_args(Frame& f) {
    const std::vector<VALUE> given = argv(f.arg(0), f.arg(1));
    const std::string spec = m.cstr(f.arg(2));
    size_t at = 0;
    auto digit = [&] {
      return at < spec.size() && isdigit(uint8_t(spec[at])) ? spec[at++] - '0'
                                                            : 0;
    };
    const size_t lead = digit(), optional = digit();
    const bool splat = at < spec.size() && spec[at] == '*' && ++at;
    const size_t post = digit();
    const bool block = at < spec.size() && spec[at] == '&';
    if (given.size() < lead + post ||
        (!splat && given.size() > lead + optional + post))
      raise("ArgumentError", "wrong number of arguments (" +
                                 std::to_string(given.size()) + " for " +
                                 std::to_string(lead + post) + ")");
    int out = 3;
    size_t next = 0;
    auto store = [&](VALUE v) {
      if (const uint32_t slot = f.arg(out))
        m.w32(slot, v);
      ++out;
    };
    for (size_t i = 0; i < lead; ++i)
      store(given[next++]);
    for (size_t i = 0; i < optional; ++i)
      store(given.size() - next > post ? given[next++] : VALUE(Qnil));
    if (splat) {
      std::vector<VALUE> more;
      while (given.size() - next > post)
        more.push_back(given[next++]);
      store(new_array(more));
    }
    for (size_t i = 0; i < post; ++i)
      store(given[next++]);
    if (block)
      store(blocks_.empty() ? VALUE(Qnil) : blocks_.back());
    return given.size();
  }

  void add_api() {
    // Classes, modules and methods.
    api("rb_define_class", [this](Frame& f) {
      return define_class(Qnil, m.cstr(f.arg(0)), f.arg(1));
    });
    api("rb_define_class_under", [this](Frame& f) {
      return define_class(f.arg(0), m.cstr(f.arg(1)), f.arg(2));
    });
    api("rb_define_module",
        [this](Frame& f) { return define_module(Qnil, m.cstr(f.arg(0))); });
    api("rb_define_module_under",
        [this](Frame& f) { return define_module(f.arg(0), m.cstr(f.arg(1))); });
    api("rb_define_method",
        [this](Frame& f) { return define(f.arg(0), 'i', f, 1), Qnil; });
    same("rb_define_protected_method", "rb_define_method");
    api("rb_define_private_method",
        [this](Frame& f) { return define(f.arg(0), 'p', f, 1), Qnil; });
    api("rb_define_singleton_method",
        [this](Frame& f) { return define(f.arg(0), 's', f, 1), Qnil; });
    api("rb_define_module_function",
        [this](Frame& f) { return define(f.arg(0), 'm', f, 1), Qnil; });
    api("rb_define_global_function",
        [this](Frame& f) { return define(Qnil, 'g', f, 0), Qnil; });
    api("rb_define_alloc_func", [this](Frame& f) {
      return ask("allocf " + encode(f.arg(0)) + " " + std::to_string(f.arg(1)));
    });
    api("rb_undef_alloc_func", [](Frame&) { return Qnil; });
    api("rb_define_alias", [this](Frame& f) {
      return call(f.arg(0), "alias_method",
                  {symbol(m.cstr(f.arg(1))), symbol(m.cstr(f.arg(2)))});
    });
    api("rb_define_attr", [this](Frame& f) {
      const VALUE name = symbol(m.cstr(f.arg(1)));
      if (f.arg(2))
        call(f.arg(0), "attr_reader", {name});
      if (f.arg(3))
        call(f.arg(0), "attr_writer", {name});
      return Qnil;
    });
    api("rb_undef_method", [this](Frame& f) {
      return call(f.arg(0), "undef_method", {symbol(m.cstr(f.arg(1)))});
    });
    api("rb_include_module",
        [this](Frame& f) { return call(f.arg(0), "include", {f.arg(1)}); });
    api("rb_extend_object",
        [this](Frame& f) { return call(f.arg(0), "extend", {f.arg(1)}); });
    api("rb_define_const", [this](Frame& f) {
      return call(f.arg(0), "const_set", {symbol(m.cstr(f.arg(1))), f.arg(2)});
    });
    api("rb_define_global_const", [this](Frame& f) {
      return call(core_class("Object"), "const_set",
                  {symbol(m.cstr(f.arg(0))), f.arg(1)});
    });
    api("rb_const_get", [this](Frame& f) {
      return call(f.arg(0), "const_get", {symbol(name_of(f.arg(1)))});
    });
    same("rb_const_get_at", "rb_const_get");
    same("rb_const_get_from", "rb_const_get");
    api("rb_const_set", [this](Frame& f) {
      return call(f.arg(0), "const_set", {symbol(name_of(f.arg(1))), f.arg(2)});
    });
    api("rb_const_defined", [this](Frame& f) {
      return uint32_t(truthy(
          call(f.arg(0), "const_defined?", {symbol(name_of(f.arg(1)))})));
    });
    api("rb_path2class",
        [this](Frame& f) { return ask("path " + to_hex(m.cstr(f.arg(0)))); });

    // Symbols.
    api("rb_intern", [this](Frame& f) { return intern(m.cstr(f.arg(0))); });
    api("rb_intern2", [this](Frame& f) {
      return intern(m.bytes(f.arg(0), f.arg(1) & 0xffff));
    });
    api("rb_intern_str",
        [this](Frame& f) { return intern(string_of(f.arg(0))); });
    api("rb_to_id", [this](Frame& f) { return intern(name_from(f.arg(0))); });
    api("rb_id2name", [this](Frame& f) { return m.dup(name_of(f.arg(0))); });
    api("rb_id2str",
        [this](Frame& f) { return new_string(name_of(f.arg(0))); });
    api("rb_sym_to_s",
        [this](Frame& f) { return new_string(name_from(f.arg(0))); });
    api("rb_str_intern",
        [this](Frame& f) { return symbol(string_of(f.arg(0))); });

    // Calls.
    api("rb_funcall", [this](Frame& f) {
      return call(f.arg(0), name_of(f.arg(1)), rest(f, 3, f.arg(2)));
    });
    api("rb_funcall2", [this](Frame& f) {
      return call(f.arg(0), name_of(f.arg(1)), argv(f.arg(2), f.arg(3)));
    });
    same("rb_funcall3", "rb_funcall2");
    api("rb_apply", [this](Frame& f) {
      return call(f.arg(0), name_of(f.arg(1)), items_of(f.arg(2)));
    });
    api("rb_class_new_instance", [this](Frame& f) {
      return call(f.arg(2), "new", argv(f.arg(0), f.arg(1)));
    });
    api("rb_obj_alloc",
        [this](Frame& f) { return call(f.arg(0), "allocate"); });
    api("rb_obj_call_init", [this](Frame& f) {
      return call(f.arg(0), "initialize", argv(f.arg(1), f.arg(2)));
    });
    api("rb_respond_to", [this](Frame& f) {
      return uint32_t(
          truthy(call(f.arg(0), "respond_to?", {symbol(name_of(f.arg(1)))})));
    });
    api("rb_eval_string",
        [this](Frame& f) { return ask("eval " + to_hex(m.cstr(f.arg(0)))); });
    api("rb_eval_string_protect", [this](Frame& f) {
      try {
        const VALUE value = ask("eval " + to_hex(m.cstr(f.arg(0))));
        if (f.arg(1))
          m.w32(f.arg(1), 0);
        return value;
      } catch (const RubyRaise& e) {
        set_errinfo(decode(e.value));
        if (f.arg(1))
          m.w32(f.arg(1), TAG_RAISE);
        return VALUE(Qnil);
      }
    });
    api("rb_scan_args", [this](Frame& f) { return scan_args(f); });
    api("rb_block_given_p", [this](Frame&) {
      return uint32_t(!blocks_.empty() && blocks_.back() != Qnil);
    });
    api("rb_block_proc", [this](Frame&) {
      return blocks_.empty() ? VALUE(Qnil) : blocks_.back();
    });
    api("rb_yield", [this](Frame& f) {
      if (blocks_.empty() || blocks_.back() == Qnil)
        raise("LocalJumpError", "no block given (yield)");
      return call(blocks_.back(), "call",
                  f.arg(0) == Qundef ? std::vector<VALUE>{}
                                     : std::vector<VALUE>{f.arg(0)});
    });
    api("rb_yield_values", [this](Frame& f) {
      if (blocks_.empty() || blocks_.back() == Qnil)
        raise("LocalJumpError", "no block given (yield)");
      return call(blocks_.back(), "call", rest(f, 1, f.arg(0)));
    });
    api("rb_proc_call", [this](Frame& f) {
      return call(f.arg(0), "call", items_of(f.arg(1)));
    });

    api("rb_proc_new",
        [this](Frame& f) { return block_of(f.arg(0), f.arg(1)); });
    // rb_iterate(it, data1, block, data2): `it` runs with `block` as its block.
    api("rb_iterate", [this](Frame& f) {
      const uint32_t it = f.arg(0);
      const VALUE data = f.arg(1), block = block_of(f.arg(2), f.arg(3));
      return with_block(block, [&] { return m.call(it, {data}); });
    });
    api("rb_each", [this](Frame& f) {
      return call(f.arg(0), "each", {},
                  blocks_.empty() ? VALUE(Qnil) : blocks_.back());
    });
    api("rb_block_call", [this](Frame& f) {
      return call(f.arg(0), name_of(f.arg(1)), argv(f.arg(2), f.arg(3)),
                  block_of(f.arg(4), f.arg(5)));
    });
    api("rb_str2cstr", [this](Frame& f) {
      const VALUE str = to_str(f.arg(0));
      if (f.arg(1))
        m.w32(f.arg(1), m.r32(str + 8));
      return m.r32(str + 12);
    });

    // Objects.
    api("rb_ivar_get", [this](Frame& f) {
      return call(f.arg(0), "instance_variable_get",
                  {symbol(name_of(f.arg(1)))});
    });
    api("rb_ivar_set", [this](Frame& f) {
      call(f.arg(0), "instance_variable_set",
           {symbol(name_of(f.arg(1))), f.arg(2)});
      return f.arg(2);
    });
    api("rb_ivar_defined", [this](Frame& f) {
      return call(f.arg(0), "instance_variable_defined?",
                  {symbol(name_of(f.arg(1)))});
    });
    api("rb_iv_get", [this](Frame& f) {
      return call(f.arg(0), "instance_variable_get",
                  {symbol(m.cstr(f.arg(1)))});
    });
    api("rb_iv_set", [this](Frame& f) {
      call(f.arg(0), "instance_variable_set",
           {symbol(m.cstr(f.arg(1))), f.arg(2)});
      return f.arg(2);
    });
    // Object#instance_variable_get and _set themselves, as scripts that reach
    // into RGSS301.dll call them: the name is a String or a Symbol.
    api("rb_obj_ivar_get", [this](Frame& f) {
      return call(f.arg(0), "instance_variable_get",
                  {symbol(name_from(f.arg(1)))});
    });
    api("rb_obj_ivar_set", [this](Frame& f) {
      call(f.arg(0), "instance_variable_set",
           {symbol(name_from(f.arg(1))), f.arg(2)});
      return f.arg(2);
    });
    api("rb_obj_class", [this](Frame& f) { return call(f.arg(0), "class"); });
    same("rb_class_of", "rb_obj_class");
    api("rb_obj_classname", [this](Frame& f) {
      return m.dup(string_of(call(call(f.arg(0), "class"), "to_s")));
    });
    api("rb_class2name",
        [this](Frame& f) { return m.dup(string_of(call(f.arg(0), "to_s"))); });
    api("rb_obj_is_kind_of",
        [this](Frame& f) { return call(f.arg(0), "is_a?", {f.arg(1)}); });
    api("rb_obj_is_instance_of", [this](Frame& f) {
      return call(f.arg(0), "instance_of?", {f.arg(1)});
    });
    api("rb_equal",
        [this](Frame& f) { return call(f.arg(0), "==", {f.arg(1)}); });
    api("rb_inspect", [this](Frame& f) { return call(f.arg(0), "inspect"); });
    api("rb_obj_as_string", [this](Frame& f) {
      return type_of(f.arg(0)) == T_STRING ? f.arg(0) : call(f.arg(0), "to_s");
    });
    api("rb_obj_dup", [this](Frame& f) { return call(f.arg(0), "dup"); });
    api("rb_obj_clone", [this](Frame& f) { return call(f.arg(0), "clone"); });
    api("rb_obj_freeze", [](Frame& f) { return f.arg(0); });
    api("rb_obj_frozen_p", [](Frame&) { return Qfalse; });
    api("rb_check_type", [this](Frame& f) {
      if (type_of(f.arg(0)) != int(f.arg(1)))
        raise("TypeError", "wrong argument type");
      return Qnil;
    });
    api("rb_data_object_alloc", [this](Frame& f) {
      const VALUE klass = f.arg(0) ? f.arg(0) : core_class("Object");
      const VALUE v = basic(24, T_DATA, klass);
      m.w32(v + 8, f.arg(2));   // dmark
      m.w32(v + 12, f.arg(3));  // dfree
      m.w32(v + 16, f.arg(1));  // data
      // The engine's object of that class; this is its mirror.
      const std::string made = peer_.ask("alloc " + encode(klass));
      const unsigned id = strtoul(made.c_str() + 1, nullptr, 10);
      objects_[id] = v;
      ids_[v] = id;
      return v;
    });
    api("rb_data_typed_object_alloc", [this](Frame& f) {
      const VALUE klass = f.arg(0) ? f.arg(0) : core_class("Object");
      const VALUE v = basic(24, T_DATA, klass);
      m.w32(v + 8, f.arg(2));  // type
      m.w32(v + 12, 1);        // typed
      m.w32(v + 16, f.arg(1));
      const std::string made = peer_.ask("alloc " + encode(klass));
      const unsigned id = strtoul(made.c_str() + 1, nullptr, 10);
      objects_[id] = v;
      ids_[v] = id;
      return v;
    });
    api("rb_check_typeddata",
        [this](Frame& f) { return m.r32(f.arg(0) + 16); });

    // Nothing is collected, so there is nothing to mark or protect.
    for (const char* name :
         {"rb_gc_mark", "rb_gc_mark_maybe", "rb_gc_register_address",
          "rb_gc_unregister_address", "rb_global_variable",
          "rb_gc_register_mark_object", "rb_gc", "rb_gc_start", "rb_secure",
          "rb_check_safe_obj", "rb_check_frozen", "rb_str_modify",
          "rb_ary_modify", "rb_thread_schedule", "rb_gc_force_recycle"})
      api(name, [](Frame&) { return Qnil; });
    api("rb_safe_level", [](Frame&) { return 0u; });
    api("rb_during_gc", [](Frame&) { return 0u; });
    api("ruby_xmalloc", [this](Frame& f) { return m.alloc(f.arg(0)); });
    api("ruby_xmalloc2",
        [this](Frame& f) { return m.alloc(f.arg(0) * f.arg(1)); });
    same("ruby_xcalloc", "ruby_xmalloc2");
    api("ruby_xrealloc",
        [this](Frame& f) { return m.realloc(f.arg(0), f.arg(1)); });
    api("ruby_xrealloc2",
        [this](Frame& f) { return m.realloc(f.arg(0), f.arg(1) * f.arg(2)); });
    api("ruby_xfree", [this](Frame& f) {
      if (f.arg(0))
        m.free(f.arg(0));
      return 0u;
    });

    // Strings.
    api("rb_str_new", [this](Frame& f) {
      return new_string(f.arg(0) ? m.bytes(f.arg(0), f.arg(1) & 0xffffff)
                                 : std::string(f.arg(1) & 0xffffff, '\0'));
    });
    for (const char* name : {"rb_tainted_str_new", "rb_usascii_str_new",
                             "rb_external_str_new", "rb_locale_str_new"})
      same(name, "rb_str_new");
    api("rb_str_new_cstr",
        [this](Frame& f) { return new_string(m.cstr(f.arg(0))); });
    for (const char* name :
         {"rb_str_new2", "rb_tainted_str_new2", "rb_tainted_str_new_cstr",
          "rb_usascii_str_new_cstr", "rb_usascii_str_new2",
          "rb_external_str_new_cstr", "rb_locale_str_new_cstr"})
      same(name, "rb_str_new_cstr");
    api("rb_enc_str_new", [this](Frame& f) {
      return new_string(m.bytes(f.arg(0), f.arg(1) & 0xffffff));
    });
    api("rb_str_buf_new", [this](Frame&) { return new_string(""); });
    api("rb_str_dup",
        [this](Frame& f) { return new_string(string_of(f.arg(0))); });
    for (const char* name : {"rb_str_new3", "rb_str_new_shared", "rb_str_new4",
                             "rb_str_new_frozen"})
      same(name, "rb_str_dup");
    api("rb_str_cat", [this](Frame& f) {
      set_string(f.arg(0),
                 string_of(f.arg(0)) + m.bytes(f.arg(1), f.arg(2) & 0xffffff));
      return f.arg(0);
    });
    same("rb_str_buf_cat", "rb_str_cat");
    api("rb_str_cat2", [this](Frame& f) {
      set_string(f.arg(0), string_of(f.arg(0)) + m.cstr(f.arg(1)));
      return f.arg(0);
    });
    same("rb_str_buf_cat2", "rb_str_cat2");
    api("rb_str_append", [this](Frame& f) {
      set_string(f.arg(0), string_of(f.arg(0)) + string_of(to_str(f.arg(1))));
      return f.arg(0);
    });
    same("rb_str_buf_append", "rb_str_append");
    same("rb_str_concat", "rb_str_append");
    api("rb_str_plus", [this](Frame& f) {
      return new_string(string_of(f.arg(0)) + string_of(to_str(f.arg(1))));
    });
    api("rb_str_resize", [this](Frame& f) {
      std::string bytes = string_of(f.arg(0));
      bytes.resize(f.arg(1) & 0xffffff);
      set_string(f.arg(0), bytes);
      return f.arg(0);
    });
    api("rb_str_set_len", [this](Frame& f) {
      m.w32(f.arg(0) + 8, f.arg(1));
      return Qnil;
    });
    api("rb_str_length", [this](Frame& f) {
      return VALUE(integer((long long)string_of(f.arg(0)).size()));
    });
    api("rb_str_cmp", [this](Frame& f) {
      return uint32_t(string_of(f.arg(0)).compare(string_of(f.arg(1))));
    });
    api("rb_str_equal", [this](Frame& f) {
      return type_of(f.arg(1)) == T_STRING &&
                     string_of(f.arg(0)) == string_of(f.arg(1))
                 ? Qtrue
                 : Qfalse;
    });
    api("rb_str_to_str", [this](Frame& f) { return to_str(f.arg(0)); });
    same("rb_String", "rb_str_to_str");
    api("rb_string_value", [this](Frame& f) {
      const VALUE str = to_str(m.r32(f.arg(0)));
      m.w32(f.arg(0), str);
      return str;
    });
    api("rb_string_value_ptr", [this](Frame& f) {
      const VALUE str = to_str(m.r32(f.arg(0)));
      m.w32(f.arg(0), str);
      return m.r32(str + 12);
    });
    same("rb_string_value_cstr", "rb_string_value_ptr");
    api("rb_sprintf", [this](Frame& f) { return new_string(format(f, 0)); });
    // Every string is bytes; an encoding is only ever handed back.
    for (const char* name :
         {"rb_utf8_encoding", "rb_ascii8bit_encoding", "rb_usascii_encoding",
          "rb_locale_encoding", "rb_default_external_encoding", "rb_enc_get",
          "rb_enc_find", "rb_enc_from_index", "rb_to_encoding"})
      api(name, [this](Frame&) { return encoding(); });
    api("rb_default_internal_encoding", [](Frame&) { return 0u; });
    for (const char* name : {"rb_enc_find_index", "rb_enc_get_index",
                             "rb_utf8_encindex", "rb_enc_to_index"})
      api(name, [](Frame&) { return 0u; });
    for (const char* name :
         {"rb_enc_associate", "rb_enc_associate_index", "rb_str_force_encoding",
          "rb_str_export", "rb_str_export_locale", "rb_str_conv_enc",
          "rb_str_encode", "rb_obj_taint", "rb_str_freeze"})
      api(name, [](Frame& f) { return f.arg(0); });

    // Arrays.
    api("rb_ary_new", [this](Frame&) { return new_array({}); });
    same("rb_ary_new2", "rb_ary_new");
    api("rb_ary_new3",
        [this](Frame& f) { return new_array(rest(f, 1, f.arg(0))); });
    api("rb_ary_new4", [this](Frame& f) {
      return new_array(f.arg(1) ? argv(f.arg(0), f.arg(1))
                                : std::vector<VALUE>(f.arg(0) & 0xffff, Qnil));
    });
    api("rb_assoc_new",
        [this](Frame& f) { return new_array({f.arg(0), f.arg(1)}); });
    api("rb_ary_push", [this](Frame& f) {
      std::vector<VALUE> items = items_of(f.arg(0));
      items.push_back(f.arg(1));
      set_items(f.arg(0), items);
      return f.arg(0);
    });
    api("rb_ary_pop", [this](Frame& f) {
      std::vector<VALUE> items = items_of(f.arg(0));
      if (items.empty())
        return VALUE(Qnil);
      const VALUE last = items.back();
      items.pop_back();
      set_items(f.arg(0), items);
      return last;
    });
    api("rb_ary_shift", [this](Frame& f) {
      std::vector<VALUE> items = items_of(f.arg(0));
      if (items.empty())
        return VALUE(Qnil);
      const VALUE first = items.front();
      items.erase(items.begin());
      set_items(f.arg(0), items);
      return first;
    });
    api("rb_ary_unshift", [this](Frame& f) {
      std::vector<VALUE> items = items_of(f.arg(0));
      items.insert(items.begin(), f.arg(1));
      set_items(f.arg(0), items);
      return f.arg(0);
    });
    api("rb_ary_entry", [this](Frame& f) {
      const std::vector<VALUE> items = items_of(f.arg(0));
      long index = int32_t(f.arg(1));
      if (index < 0)
        index += items.size();
      return index >= 0 && size_t(index) < items.size() ? items[index]
                                                        : VALUE(Qnil);
    });
    api("rb_ary_store", [this](Frame& f) {
      std::vector<VALUE> items = items_of(f.arg(0));
      long index = int32_t(f.arg(1));
      if (index < 0)
        index += items.size();
      if (index < 0 || index > 0xfffff)
        raise("IndexError", "index out of array");
      if (size_t(index) >= items.size())
        items.resize(index + 1, Qnil);
      items[index] = f.arg(2);
      set_items(f.arg(0), items);
      return Qnil;
    });
    api("rb_ary_clear", [this](Frame& f) {
      set_items(f.arg(0), {});
      return f.arg(0);
    });
    api("rb_ary_dup",
        [this](Frame& f) { return new_array(items_of(f.arg(0))); });
    api("rb_ary_concat", [this](Frame& f) {
      std::vector<VALUE> items = items_of(f.arg(0));
      const std::vector<VALUE> more = items_of(f.arg(1));
      items.insert(items.end(), more.begin(), more.end());
      set_items(f.arg(0), items);
      return f.arg(0);
    });
    api("rb_ary_join", [this](Frame& f) {
      return call(f.arg(0), "join",
                  f.arg(1) == Qnil ? std::vector<VALUE>{}
                                   : std::vector<VALUE>{f.arg(1)});
    });
    api("rb_ary_includes",
        [this](Frame& f) { return call(f.arg(0), "include?", {f.arg(1)}); });
    api("rb_Array", [this](Frame& f) {
      return type_of(f.arg(0)) == T_ARRAY ? f.arg(0)
             : f.arg(0) == Qnil           ? new_array({})
                                          : new_array({f.arg(0)});
    });
    api("rb_check_array_type", [this](Frame& f) {
      return type_of(f.arg(0)) == T_ARRAY ? f.arg(0) : VALUE(Qnil);
    });
    api("rb_check_string_type", [this](Frame& f) {
      return type_of(f.arg(0)) == T_STRING ? f.arg(0) : VALUE(Qnil);
    });

    // Hashes live in the engine.
    api("rb_hash_new",
        [this](Frame&) { return call(core_class("Hash"), "new"); });
    api("rb_hash_aref",
        [this](Frame& f) { return call(f.arg(0), "[]", {f.arg(1)}); });
    same("rb_hash_lookup", "rb_hash_aref");
    api("rb_hash_aset", [this](Frame& f) {
      call(f.arg(0), "[]=", {f.arg(1), f.arg(2)});
      return f.arg(2);
    });
    api("rb_hash_delete",
        [this](Frame& f) { return call(f.arg(0), "delete", {f.arg(1)}); });
    api("rb_hash_size", [this](Frame& f) { return call(f.arg(0), "size"); });

    // Numbers.
    api("rb_num2long",
        [this](Frame& f) { return uint32_t(to_integer(f.arg(0))); });
    for (const char* name :
         {"rb_num2ulong", "rb_num2int", "rb_num2uint", "rb_fix2int",
          "rb_num2fix", "rb_num2short", "rb_num2ushort", "rb_num2chr"})
      same(name, "rb_num2long");
    api("rb_num2ll", [this](Frame& f) {
      const long long value = to_integer(f.arg(0));
      m.set(EDX, uint32_t(uint64_t(value) >> 32));
      return uint32_t(value);
    });
    same("rb_num2ull", "rb_num2ll");
    api("rb_int2inum",
        [this](Frame& f) { return integer((long long)int32_t(f.arg(0))); });
    same("rb_int2big", "rb_int2inum");
    api("rb_uint2inum",
        [this](Frame& f) { return integer((long long)f.arg(0)); });
    same("rb_uint2big", "rb_uint2inum");
    api("rb_ll2inum", [this](Frame& f) {
      return integer((long long)(uint64_t(f.arg(1)) << 32 | f.arg(0)));
    });
    api("rb_ull2inum", [this](Frame& f) {
      return integer(std::to_string(uint64_t(f.arg(1)) << 32 | f.arg(0)));
    });
    api("rb_Integer",
        [this](Frame& f) { return integer(to_integer(f.arg(0))); });
    same("rb_to_int", "rb_Integer");
    real("rb_num2dbl", [this](Frame& f) { return to_double(f.arg(0)); });
    real("rb_big2dbl", [this](Frame& f) { return to_double(f.arg(0)); });
    api("rb_float_new", [this](Frame& f) {
      const uint32_t words[2] = {f.arg(0), f.arg(1)};
      double value;
      memcpy(&value, words, 8);
      return new_float(value);
    });
    api("rb_Float",
        [this](Frame& f) { return new_float(to_double(f.arg(0))); });
    api("rb_dbl2big", [this](Frame& f) {
      const uint32_t words[2] = {f.arg(0), f.arg(1)};
      double value;
      memcpy(&value, words, 8);
      return integer((long long)value);
    });

    // Exceptions.
    api("rb_raise", [this](Frame& f) -> uint32_t {
      throw RubyRaise{
          encode(call(f.arg(0), "new", {new_string(format(f, 1))}))};
    });
    api("rb_exc_raise",
        [this](Frame& f) -> uint32_t { throw RubyRaise{encode(f.arg(0))}; });
    api("rb_exc_new", [this](Frame& f) {
      return call(f.arg(0), "new",
                  {new_string(m.bytes(f.arg(1), f.arg(2) & 0xffffff))});
    });
    api("rb_exc_new2", [this](Frame& f) {
      return call(f.arg(0), "new", {new_string(m.cstr(f.arg(1)))});
    });
    api("rb_exc_new3",
        [this](Frame& f) { return call(f.arg(0), "new", {f.arg(1)}); });
    api("rb_bug", [this](Frame& f) -> uint32_t {
      throw GuestError("rb_bug: " + format(f, 0));
    });
    api("rb_fatal", [this](Frame& f) -> uint32_t {
      throw GuestError("rb_fatal: " + format(f, 0));
    });
    api("rb_notimplement", [this](Frame&) -> uint32_t {
      raise("NotImplementedError", "not implemented");
    });
    api("rb_sys_fail", [this](Frame& f) -> uint32_t {
      raise("RuntimeError", f.arg(0) ? m.cstr(f.arg(0)) : "system call failed");
    });
    api("rb_error_frozen", [this](Frame& f) -> uint32_t {
      raise("RuntimeError", "can't modify frozen " + m.cstr(f.arg(0)));
    });
    api("rb_warn", [this](Frame& f) {
      fprintf(stderr, "warning: %s\n", format(f, 0).c_str());
      return Qnil;
    });
    same("rb_warning", "rb_warn");
    api("rb_p", [this](Frame& f) {
      printf("%s\n", string_of(call(f.arg(0), "inspect")).c_str());
      return Qnil;
    });
    api("rb_errinfo", [this](Frame&) { return errinfo_; });
    api("rb_set_errinfo", [this](Frame& f) {
      set_errinfo(f.arg(0));
      return Qnil;
    });
    api("rb_protect", [this](Frame& f) {
      try {
        const VALUE value = m.call(f.arg(0), {f.arg(1)});
        if (f.arg(2))
          m.w32(f.arg(2), 0);
        return value;
      } catch (const RubyRaise& e) {
        set_errinfo(decode(e.value));
        if (f.arg(2))
          m.w32(f.arg(2), TAG_RAISE);
        return VALUE(Qnil);
      }
    });
    api("rb_jump_tag",
        [this](Frame&) -> uint32_t { throw RubyRaise{encode(errinfo_)}; });
    api("rb_rescue", [this](Frame& f) {
      try {
        return m.call(f.arg(0), {f.arg(1)});
      } catch (const RubyRaise& e) {
        set_errinfo(decode(e.value));
        return f.arg(2) ? m.call(f.arg(2), {f.arg(3), errinfo_}) : VALUE(Qnil);
      }
    });
    same("rb_rescue2", "rb_rescue");
    api("rb_ensure", [this](Frame& f) {
      VALUE value;
      try {
        value = m.call(f.arg(0), {f.arg(1)});
      } catch (const RubyRaise&) {
        m.call(f.arg(2), {f.arg(3)});
        throw;
      }
      m.call(f.arg(2), {f.arg(3)});
      return value;
    });
  }

  void set_errinfo(VALUE v) {
    errinfo_ = v;
    if (errinfo_cell_)
      m.w32(errinfo_cell_, v);
  }
  // A Proc of the engine's that runs function(yielded, data). `data` is the
  // extension's own, often a pointer, so it stays here.
  VALUE block_of(uint32_t function, uint32_t data) {
    c_blocks_.emplace_back(function, data);
    return ask("proc " + std::to_string(c_blocks_.size() - 1));
  }
  // Runs `body` with `block` as the block of the C code it calls.
  template <class F>
  VALUE with_block(VALUE block, F body) {
    struct Block {
      std::vector<VALUE>& blocks;
      ~Block() { blocks.pop_back(); }
    } pushed{blocks_};
    blocks_.push_back(block);
    return body();
  }

  VALUE to_str(VALUE v) {
    return type_of(v) == T_STRING ? v : call(v, "to_str");
  }
  // One rb_encoding for all: only its name is ever read.
  uint32_t encoding() {
    if (!encoding_) {
      encoding_ = m.alloc(64);
      m.w32(encoding_ + 44, m.dup("ASCII-8BIT"));  // OnigEncodingType::name
    }
    return encoding_;
  }

  // The functions scripts call inside RGSS301.dll by address.
  void map_rgss() {
    static const std::pair<uint32_t, const char*> offsets[] = {
        {0x30D20, "rb_funcall2"},
        {0x30410, "rb_eval_string"},
        {0x30440, "rb_eval_string_protect"},
        {0x33E60, "rb_class_new_instance"},
        {0x341F0, "rb_obj_ivar_get"},
        {0x34230, "rb_obj_ivar_set"},
        {0x364C0, "rb_str_new"},
        {0x365B0, "rb_usascii_str_new_cstr"},
        {0x48400, "rb_intern"},
        {0x5E960, "rb_define_class"},
        {0x5E990, "rb_define_module"},
        {0x5EF70, "rb_define_method"},
        {0x5F1E0, "rb_define_module_function"},
        {0x5F380, "rb_scan_args"},
        {0x683D0, "rb_iv_set"},
        {0x68320, "rb_define_global_const"},
        {0x6A240, "rb_protect"},
        {0x88F70, "rb_ary_new"},
        {0x89CC0, "rb_ary_entry"},
    };
    m.map(RGSS_BASE, RGSS_SIZE);
    auto place = [this](uint32_t offset, const std::string& name) {
      auto it = api_.find(name);
      if (offset >= RGSS_SIZE - 2 || it == api_.end()) {
        fprintf(stderr, "rgss-dll-emu: RGSS_DLL_OFFSETS: no %s at %X\n",
                name.c_str(), unsigned(offset));
        return;
      }
      m.w16(RGSS_BASE + offset, 0xFFFF);  // an invalid instruction
      rgss_[RGSS_BASE + offset] = it->second;
    };
    // Another build of the DLL: "341F0=rb_obj_ivar_get,34230=..." replaces
    // the table.
    if (const char* given = getenv("RGSS_DLL_OFFSETS")) {
      for (const std::string& entry : split_on(given, ','))
        if (const size_t equals = entry.find('='); equals != std::string::npos)
          place(strtoul(entry.c_str(), nullptr, 16), entry.substr(equals + 1));
    } else {
      for (const auto& entry : offsets)
        place(entry.first, entry.second);
    }
    m.trap_range(RGSS_BASE, RGSS_BASE + RGSS_SIZE - 1,
                 [this](uint32_t at) -> const Trap* {
                   auto it = rgss_.find(at);
                   return it == rgss_.end() ? nullptr : &it->second;
                 });
  }

  static constexpr uint32_t TAG_RAISE = 6;

  Machine& m;
  Runtime& runtime_;
  Peer& peer_;
  std::map<std::string, Trap> api_;
  std::map<uint32_t, Trap> rgss_;
  std::map<std::string, uint32_t> resolved_;
  std::vector<std::pair<std::string, uint32_t>> unbound_;
  std::map<std::string, VALUE> core_;
  std::map<unsigned, VALUE> objects_;  // engine id -> mirror
  std::map<VALUE, unsigned> ids_;
  std::map<VALUE, std::string> bigs_;  // mirror -> digits
  std::set<VALUE> values_;             // mirrors that are copies
  std::map<std::string, uint32_t> symbols_;
  std::vector<std::string> names_;
  std::vector<VALUE> blocks_;  // the block of each method being run
  std::vector<std::pair<uint32_t, uint32_t>> c_blocks_;
  VALUE errinfo_ = Qnil;
  bool chosen_ = false;
  uint32_t errinfo_cell_ = 0;  // 1.8's ruby_errinfo variable
  uint32_t encoding_ = 0;
};

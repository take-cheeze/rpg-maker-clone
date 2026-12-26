// The `--serve` protocol of rgss-dll-host and rgss-dll-emu, one line each way
// per step. The engine's side is Win32API in mruby-rpgxp's rgss_library.rb.
//
// `X dll function export arg...` calls a DLL function. `dll` and `function`
// carry `%XX` for bytes that are not graphic ASCII; `export` is `l` (integer),
// `p` (C string) or `v`. An argument is `i<unsigned decimal>` or `p<hex>`, a
// buffer the function gets a pointer to, followed by a NUL. Reply lines start
// with '\x01' so a DLL's own output cannot be mistaken for them: `B index hex`
// for each buffer the call changed, `P address hex` for each shared string it
// changed, then `R value` (`p<hex>` for a string, `n`
// for a null one), or `U` if the DLL or function is not loaded here, or `E
// reason` if the call faulted; then a lone ".".
//
// `P 0 hex` shares a string: `R i<address>` is where the DLLs find it, for a
// script that packs the address into another string or an integer. `P address
// hex` writes it again, `P address` forgets it. `G address size` replies `R
// s<hex>` with what stands at any address, up to its NUL without a size, or `R
// n` if that is no memory.
//
// Of Windows' own functions a script reaches those that work on addresses
// (WINDOWS_FUNCTIONS): what it moves, loads and calls is the DLLs' memory.
//
// DLLs that draw on a Bitmap take its `object_id` and read RGSS's own memory
// behind it. `W id width height hex` (RGBA, top row first) gives the host the
// pixels of the engine's bitmap `id` and replies `R i<address>`, where such a
// DLL finds them laid out as RGSS1 does; `F id` replies `R s<hex>` with the
// pixels if a DLL changed them, else `R n`.
//
// The plugins of NScripter get pictures as 24-bit DIBs, bottom row first:
// `D id dll width height [hex]` has a layer's `Draw(pixels, RECT*)` draw on the
// RGBA picture given, or on the last one of layer `id`, and replies `R s<hex>`.
// `S dll args width height ms old new` (hex, with the NUL of `args`) starts its
// `Effect` in
// rgss-dll-host.exe, which has GDI (host.cpp), and replies `R 1`; then `S`
// replies with the screen it has drawn so far, `R u` if that has not changed or
// `R n` once the effect has ended.
//
// rgss-dll-emu also runs Ruby extensions (ruby_api.hpp). Ruby values are
// `n`, `t`, `f`, `i<decimal>`, `d<hex of a double>`, `s<hex>`, `y<hex>` (a
// Symbol), `a<count>` followed by that many values, and `o<id>` for any other
// object, which the engine numbers; the engine adds `:<kind>:<class id>`
// (kind `o`, `c` class, `m` module, `h` Hash).
// - `L file init` (hex) runs an extension's Init function.
// - `M function argc self block arg...` runs a method's C function; `B index
//   value` reports a changed String or Array argument, `T exception` a raise.
// - `K block value` yields a value to a C block the host asked a Proc for.
// - `A value` replies `R i<address>` of the value's mirror, `I address` the
//   value, `H name` (hex) the address standing in for that RGSS DLL.
// Extensions for Ruby 1.8 (RGSS1, RGSS2) get its object layout instead of
// 1.9's; an imported "msvcrt-ruby18" or the DLL named to `H` tells which.
// While it answers, the host may ask the engine: `Q call receiver name block
// arg...`, `Q class outer name super`, `Q module outer name`, `Q def class
// kind name function argc` (kind `i`, `p` private, `s` singleton, `m` module
// function, `g` global), `Q allocf class function`, `Q alloc class`, `Q proc
// block`, `Q path name`, `Q eval code`, each ended by a lone "." like a reply.
// The engine answers `= value` or `! exception`, and may send requests of its
// own first.
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <initializer_list>
#include <map>
#include <string>
#include <vector>

#include "../dynrpg-host/protocol.hpp"

// "System\\Input.DLL" -> "input": how a script's name finds a loaded DLL.
inline std::string dll_key(std::string name) {
  name.erase(0, name.find_last_of("/\\") + 1);
  for (char& c : name)
    if (c >= 'A' && c <= 'Z')
      c += 'a' - 'A';
  if (name.size() > 4 && name.compare(name.size() - 4, 4, ".dll") == 0)
    name.erase(name.size() - 4);
  return name;
}

inline std::string to_hex(const std::string& bytes) {
  static const char digits[] = "0123456789abcdef";
  std::string out;
  out.reserve(bytes.size() * 2);
  for (unsigned char c : bytes) {
    out.push_back(digits[c >> 4]);
    out.push_back(digits[c & 15]);
  }
  return out;
}

inline std::string from_hex(const std::string& hex) {
  const auto digit = [](char c) {
    return c <= '9' ? c - '0' : (c | 0x20) - 'a' + 10;
  };
  std::string out;
  out.reserve(hex.size() / 2);
  for (size_t i = 0; i + 1 < hex.size(); i += 2)
    out.push_back(char(digit(hex[i]) << 4 | digit(hex[i + 1])));
  return out;
}

// stdout is unbuffered, and MinGW's printf then writes byte by byte: a picture
// goes out in one write.
inline void reply_picture(const std::string& rgba) {
  const std::string line = "\n\x01R s" + to_hex(rgba) + "\n";
  fwrite(line.data(), 1, line.size(), stdout);
}

const char* const WINDOWS_FUNCTIONS[][2] = {
    {"kernel32", "RtlMoveMemory"},  {"kernel32", "RtlCopyMemory"},
    {"kernel32", "RtlZeroMemory"},  {"kernel32", "RtlFillMemory"},
    {"kernel32", "LoadLibraryA"},   {"kernel32", "GetModuleHandleA"},
    {"kernel32", "GetProcAddress"}, {"kernel32", "FreeLibrary"},
    {"user32", "CallWindowProcA"},
};

// The name Windows has for the script's, or null for one it does not reach.
inline const char* windows_function(const std::string& dll,
                                    const std::string& name) {
  for (const auto& f : WINDOWS_FUNCTIONS)
    if (dll == f[0] && (name == f[1] || name + "A" == f[1]))
      return f[1];
  return nullptr;
}

// Strings a script has shared: their address => what the engine has of them.
inline std::map<uint32_t, std::string>& shared_strings() {
  static std::map<uint32_t, std::string> strings;
  return strings;
}

template <class Host>
bool answer_shared(Host& host, const std::string& line) {
  char* end;
  uint32_t at = uint32_t(strtoul(line.c_str() + 2, &end, 10));
  if (line.compare(0, 2, "G ") == 0) {
    std::string out;
    const bool ok = *end ? host.get(at, strtoul(end, nullptr, 10), out)
                         : host.cstr(at, out);
    if (ok)
      printf("\n\x01R s%s\n", to_hex(out).c_str());
    else
      printf("\n\x01R n\n");
    return true;
  }
  if (line.compare(0, 2, "P ") != 0)
    return false;
  auto& strings = shared_strings();
  if (!*end) {
    if (strings.erase(at))
      host.drop(at);
  } else {
    const std::string bytes = from_hex(end + 1);
    if (!at)
      at = host.put(bytes + '\0');
    else if (strings.count(at) && strings[at].size() == bytes.size())
      host.poke(at, bytes);
    else
      return false;
    strings[at] = bytes;
  }
  printf("\n\x01R i%u\n", unsigned(at));
  return true;
}

// `Host` supplies: find(dll, function) -> address or 0; put(bytes) -> the
// address of a copy the DLL can write to; get(address, size, out),
// cstr(address, out) and call(address, args, result, error), false when memory
// or the call faulted; drop(address).
template <class Host>
void answer_call(Host& host, const std::string& line) {
  std::vector<std::string> words;
  for (size_t begin = 2; begin < line.size();) {
    size_t end = line.find(' ', begin);
    if (end == std::string::npos)
      end = line.size();
    if (end > begin)
      words.push_back(line.substr(begin, end - begin));
    begin = end + 1;
  }
  if (words.size() < 3) {
    printf(
        "\n\x01"
        "E malformed request\n");
    return;
  }
  const uint32_t address = host.find(dll_key(unescape(words[0].c_str())),
                                     unescape(words[1].c_str()));
  if (!address) {
    printf("\n\x01U\n");
    return;
  }
  struct Buffer {
    size_t index;
    uint32_t at;
    std::string sent;
  };
  std::vector<uint32_t> args;
  std::vector<Buffer> buffers;
  for (size_t i = 3; i < words.size(); ++i) {
    if (words[i][0] == 'p') {
      std::string bytes = from_hex(words[i].substr(1));
      const uint32_t at = host.put(bytes + '\0');
      buffers.push_back({i - 3, at, bytes});
      args.push_back(at);
    } else {
      args.push_back(uint32_t(strtoul(words[i].c_str() + 1, nullptr, 10)));
    }
  }
  uint32_t result = 0;
  std::string error, text;
  bool ok = host.call(address, args, result, error);
  for (const Buffer& b : buffers) {
    std::string now;
    if (ok && host.get(b.at, b.sent.size(), now) && now != b.sent)
      printf(
          "\n\x01"
          "B %u %s\n",
          unsigned(b.index), to_hex(now).c_str());
    host.drop(b.at);
  }
  for (auto& s : shared_strings()) {
    std::string now;
    if (!ok || !host.get(s.first, s.second.size(), now) || now == s.second)
      continue;
    printf(
        "\n\x01"
        "P %u %s\n",
        unsigned(s.first), to_hex(now).c_str());
    s.second = now;
  }
  if (ok && words[2] == "p" && result && !host.cstr(result, text)) {
    ok = false;
    error = "the result is not a readable string";
  }
  if (!ok)
    printf(
        "\n\x01"
        "E %s\n",
        error.c_str());
  else if (words[2] != "p")
    printf(
        "\n\x01"
        "R %u\n",
        unsigned(result));
  else if (result)
    printf(
        "\n\x01"
        "R p%s\n",
        to_hex(text).c_str());
  else
    printf(
        "\n\x01"
        "R n\n");
}

// A Bitmap as RGSS1 keeps it, for DLLs that are handed `object_id`: twice that
// is the address of the Ruby object, an RData whose data leads to the pixels.
//   object:  flags, class, mark, free, data -> holder
//   holder:  ?, ?, -> info
//   info:    ?, ?, -> BITMAPINFOHEADER, -> first (top) row, -> last row
// Rows are BGRA and stored bottom row first, so the last row starts the buffer.
struct BitmapMirror {
  uint32_t object = 0, header = 0, info = 0, pixels = 0;
  uint32_t width = 0, height = 0;
  std::string sent;  // the pixels as the DLLs last got them
};

inline std::string swap_rows_and_channels(const std::string& in,
                                          uint32_t width,
                                          uint32_t height) {
  std::string out(in.size(), '\0');
  for (uint32_t y = 0; y < height; ++y) {
    const char* from = in.data() + size_t(y) * width * 4;
    char* to = &out[size_t(height - 1 - y) * width * 4];
    for (uint32_t x = 0; x < width; ++x, from += 4, to += 4) {
      to[0] = from[2];
      to[1] = from[1];
      to[2] = from[0];
      to[3] = from[3];
    }
  }
  return out;
}

inline std::string words_of(std::initializer_list<uint32_t> words) {
  std::string out;
  for (uint32_t word : words)
    out.append(reinterpret_cast<const char*>(&word), 4);
  return out;
}

template <class Host>
bool answer_bitmap(Host& host, const std::string& line) {
  static std::map<unsigned, BitmapMirror> mirrors;
  unsigned id = 0, width = 0, height = 0;
  int at = 0;
  if (sscanf(line.c_str(), "W %u %u %u %n", &id, &width, &height, &at) == 3 &&
      at && width && height && width <= 16384 && height <= 16384) {
    const std::string rgba = from_hex(line.substr(at));
    if (rgba.size() != size_t(width) * height * 4)
      return false;
    BitmapMirror& b = mirrors[id];
    const std::string pixels = swap_rows_and_channels(rgba, width, height);
    if (!b.object) {
      b.object = host.put(std::string(20, '\0'));
      b.header = host.put(std::string(40, '\0'));
      b.info = host.put(std::string(20, '\0'));
      const uint32_t holder = host.put(words_of({0, 0, b.info}));
      // The flags of an RGSS1 Bitmap, which tktk_bitmap.dll checks.
      host.poke(b.object, words_of({0x222, 0, 0, 0, holder}));
    }
    if (b.width != width || b.height != height) {
      if (b.pixels)
        host.drop(b.pixels);
      b.pixels = host.put(pixels);
      b.width = width;
      b.height = height;
      // BITMAPINFOHEADER: size, width, height, planes and bit count.
      host.poke(b.header, words_of({40, width, height, 1 | 32 << 16}));
      host.poke(b.info,
                words_of({0, 0, b.header, b.pixels + (height - 1) * width * 4,
                          b.pixels}));
    } else {
      host.poke(b.pixels, pixels);
    }
    b.sent = pixels;
    printf("\n\x01R i%u\n", unsigned(b.object));
    return true;
  }
  if (sscanf(line.c_str(), "F %u", &id) == 1 && mirrors.count(id)) {
    BitmapMirror& b = mirrors[id];
    std::string now;
    if (!host.get(b.pixels, b.sent.size(), now) || now == b.sent) {
      printf("\n\x01R n\n");
    } else {
      b.sent = now;
      reply_picture(swap_rows_and_channels(now, b.width, b.height));
    }
    return true;
  }
  return false;
}

inline size_t dib24_stride(uint32_t width) {
  return (size_t(width) * 3 + 3) / 4 * 4;
}

inline std::string rgba_to_dib24(const std::string& in,
                                 uint32_t width,
                                 uint32_t height) {
  const size_t stride = dib24_stride(width);
  std::string out(stride * height, '\0');
  for (uint32_t y = 0; y < height; ++y) {
    const char* from = in.data() + size_t(y) * width * 4;
    char* to = &out[(height - 1 - y) * stride];
    for (uint32_t x = 0; x < width; ++x, from += 4, to += 3) {
      to[0] = from[2];
      to[1] = from[1];
      to[2] = from[0];
    }
  }
  return out;
}

inline std::string dib24_to_rgba(const std::string& in,
                                 uint32_t width,
                                 uint32_t height) {
  const size_t stride = dib24_stride(width);
  std::string out(size_t(width) * height * 4, '\xff');
  for (uint32_t y = 0; y < height; ++y) {
    const char* from = in.data() + (height - 1 - y) * stride;
    char* to = &out[size_t(y) * width * 4];
    for (uint32_t x = 0; x < width; ++x, from += 3, to += 4) {
      to[0] = from[2];
      to[1] = from[1];
      to[2] = from[0];
    }
  }
  return out;
}

inline bool picture_size(uint32_t width, uint32_t height) {
  return width && height && width <= 16384 && height <= 16384;
}

// A layer of NScripter: the DLL draws on a copy of the picture beneath it.
template <class Host>
bool answer_layer(Host& host, const std::string& line) {
  struct Layer {
    uint32_t pixels = 0, rect = 0, width = 0, height = 0;
    std::string under;
  };
  static std::map<unsigned, Layer> layers;
  unsigned id = 0, width = 0, height = 0;
  int at = 0;
  char name[256];
  if (sscanf(line.c_str(), "D %u %255s %u %u%n", &id, name, &width, &height,
             &at) != 4 ||
      !picture_size(width, height))
    return false;
  const uint32_t draw = host.find(dll_key(unescape(name)), "Draw");
  if (!draw)
    return false;
  Layer& layer = layers[id];
  const size_t size = dib24_stride(width) * height;
  if (size_t(at) < line.size()) {
    const std::string rgba = from_hex(line.substr(at + 1));
    if (rgba.size() != size_t(width) * height * 4)
      return false;
    layer.under = rgba_to_dib24(rgba, width, height);
  }
  if (layer.under.size() != size)
    return false;
  if (layer.width != width || layer.height != height) {
    if (layer.pixels) {
      host.drop(layer.pixels);
      host.drop(layer.rect);
    }
    layer.pixels = host.put(layer.under);
    layer.rect = host.put(std::string(16, '\0'));
    layer.width = width;
    layer.height = height;
  } else {
    host.poke(layer.pixels, layer.under);
  }
  // NScripter's rectangles hold their last column and row.
  host.poke(layer.rect, words_of({0, 0, width - 1, height - 1}));
  uint32_t result = 0;
  std::string error = "the picture cannot be read", drawn;
  if (host.call(draw, {layer.pixels, layer.rect}, result, error) &&
      host.get(layer.pixels, size, drawn))
    reply_picture(dib24_to_rgba(drawn, width, height));
  else
    printf(
        "\n\x01"
        "E %s\n",
        error.c_str());
  return true;
}

// `host.other(line)` answers what is not an `X`; false if it cannot.
template <class Host>
void answer(Host& host, const std::string& line) {
  if (line.empty() || line == ".")
    return;
  if (line.compare(0, 2, "X ") == 0)
    answer_call(host, line);
  else if (!answer_shared(host, line) && !answer_bitmap(host, line) &&
           !answer_layer(host, line) && !host.other(line))
    printf("\n\x01U\n");
  printf("\n\x01.\n");
}

template <class Host>
void answer_calls(Host& host) {
  std::string line;
  while (read_line(line))
    answer(host, line);
}

// The `--serve` protocol of rgss-dll-host and rgss-dll-emu, one line each way
// per step. The engine's side is Win32API in mruby-rpgxp's rgss_library.rb.
//
// `X dll function export arg...` calls a DLL function. `dll` and `function`
// carry `%XX` for bytes that are not graphic ASCII; `export` is `l` (integer),
// `p` (C string) or `v`. An argument is `i<unsigned decimal>` or `p<hex>`, a
// buffer the function gets a pointer to, followed by a NUL. Reply lines start
// with '\x01' so a DLL's own output cannot be mistaken for them: `B index hex`
// for each buffer the call changed, then `R value` (`p<hex>` for a string, `n`
// for a null one), or `U` if the DLL or function is not loaded here, or `E
// reason` if the call faulted; then a lone ".".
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
  for (unsigned char c : bytes) {
    out.push_back(digits[c >> 4]);
    out.push_back(digits[c & 15]);
  }
  return out;
}

inline std::string from_hex(const std::string& hex) {
  std::string out;
  for (size_t i = 0; i + 1 < hex.size(); i += 2)
    out.push_back(char(strtoul(hex.substr(i, 2).c_str(), nullptr, 16)));
  return out;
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

// `host.other(line)` answers what is not an `X`; false if it cannot.
template <class Host>
void answer(Host& host, const std::string& line) {
  if (line.empty() || line == ".")
    return;
  if (line.compare(0, 2, "X ") == 0)
    answer_call(host, line);
  else if (!host.other(line))
    printf("\n\x01U\n");
  printf("\n\x01.\n");
}

template <class Host>
void answer_calls(Host& host) {
  std::string line;
  while (read_line(line))
    answer(host, line);
}

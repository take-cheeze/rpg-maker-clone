// Shared TrueType/WOFF font loading and measurement (see rgss_font.hxx).
//
// This is the single translation unit that compiles the stb_truetype
// implementation for the whole build. Not compiled on WIO_TERMINAL, where
// TrueType is disabled and only the built-in shinonome bitmap font is used.

#if !defined(WIO_TERMINAL)

#define STB_TRUETYPE_IMPLEMENTATION
#include "rgss_font.hxx"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <map>

#if !defined(MAIX_BUILD)
#include <dirent.h>
#endif

// stbi_zlib_decode_buffer (compiled in lib.cxx via STB_IMAGE_IMPLEMENTATION)
// backs WOFF 1.0 table decompression without adding a zlib dependency.
#include <stb_image.h>

#include "terminal.hxx"

namespace rgss {
namespace {

std::string lower_ext(const std::string& name) {
  const size_t dot = name.rfind('.');
  if (dot == std::string::npos)
    return std::string();
  std::string ext = name.substr(dot);
  for (char& ch : ext)
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  return ext;
}

// Lowercased, alphanumeric-only copy of a font name, so a family such as
// "VL Gothic" leniently matches a file like "VL-Gothic-Regular.ttf".
std::string font_key(std::string_view s) {
  std::string r;
  for (const unsigned char c : s)
    if (std::isalnum(c))
      r.push_back(static_cast<char>(std::tolower(c)));
  return r;
}

uint32_t be32(const uint8_t* p) {
  return (static_cast<uint32_t>(p[0]) << 24) |
         (static_cast<uint32_t>(p[1]) << 16) |
         (static_cast<uint32_t>(p[2]) << 8) | static_cast<uint32_t>(p[3]);
}

uint16_t be16(const uint8_t* p) {
  return static_cast<uint16_t>((p[0] << 8) | p[1]);
}

void put32(std::vector<uint8_t>& v, size_t at, uint32_t x) {
  v[at] = static_cast<uint8_t>(x >> 24);
  v[at + 1] = static_cast<uint8_t>(x >> 16);
  v[at + 2] = static_cast<uint8_t>(x >> 8);
  v[at + 3] = static_cast<uint8_t>(x);
}

void put16(std::vector<uint8_t>& v, size_t at, uint16_t x) {
  v[at] = static_cast<uint8_t>(x >> 8);
  v[at + 1] = static_cast<uint8_t>(x);
}

// The advance of `c` in MS PGothic in sixteenths of an em, or 0 where the
// stand-in font keeps its own (Latin, and kanji, which are one em in both).
int pgothic_sixteenths(uint32_t c) {
  static const char kana[] =  // U+3000..U+30FF
      "bbbggggg8888888888gg88gggggggggggggggggggggggggg"
      "gggggggggggggggggcfdfabcedfggee9dfgdececcfgggfff"
      "feedffeeceefggggggfffgggggggggegggdegegcedcegeeg"
      "ggefggggggg88cbggceadcfcedfdfffdfffdeggeeeffgdec"
      "fffcefefabffdfbgggceedeeffffffebgcedgdfacdcgeecf"
      "ggdefccgggg8fccg";
  static const char forms[] =  // U+FF00..U+FF9F
      "gggggggg88ggbgbgbbbbbbbbbb88gggggbdccbacc4acbfcd"
      "bdccacbgaaa8g88g89a9a959a44a4faaaa695a8c8888g8gg"
      "g7777798888888888a9aaa9a9a9b9aa99a9a7aa9a8a89aaa"
      "7b8aba898b999944";
  const char digit = c >= 0x3000 && c <= 0x30ff   ? kana[c - 0x3000]
                     : c >= 0xff00 && c <= 0xff9f ? forms[c - 0xff00]
                     : c >= 0x2018 && c <= 0x201d ? '8'
                                                  : '0';
  return digit <= '9' ? digit - '0' : digit - 'a' + 10;
}

}  // namespace

GlyphPlace glyph_place(const FontFace& f,
                       uint32_t c,
                       float scale,
                       double px,
                       bool pgothic) {
  int adv = 0, lsb = 0;
  stbtt_GetCodepointHMetrics(&f.info, static_cast<int>(c), &adv, &lsb);
  GlyphPlace p{scale * adv, scale, 0};
  const int sixteenths = pgothic ? pgothic_sixteenths(c) : 0;
  if (sixteenths == 0)
    return p;
  const double full = p.advance;
  p.advance = px * sixteenths / 16;
  int x0 = 0, y0 = 0, x1 = 0, y1 = 0;
  if (!stbtt_GetCodepointBox(&f.info, static_cast<int>(c), &x0, &y0, &x1,
                             &y1) ||
      x1 <= x0)
    return p;
  double ink = scale * (x1 - x0);
  const double left =
      full > ink ? std::clamp(scale * x0 / (full - ink), 0.0, 1.0) : 0.5;
  const double room = p.advance * 15 / 16;
  if (ink > room) {
    p.scale_x = static_cast<float>(scale * room / ink);
    ink = room;
  }
  p.shift = left * (p.advance - ink) - p.scale_x * x0;
  return p;
}

bool has_font_ext(const std::string& name, bool include_woff) {
  const std::string ext = lower_ext(name);
  if (ext == ".ttf" || ext == ".otf" || ext == ".ttc")
    return true;
  return include_woff && ext == ".woff";
}

// Unpack a WOFF 1.0 file into the bare sfnt (TrueType/OpenType) font it wraps.
// WOFF2 ("wOF2", Brotli + transformed glyf) is rejected by unpack_font_bytes.
bool woff_to_sfnt(const std::vector<uint8_t>& in, std::vector<uint8_t>& out) {
  if (in.size() < 44)
    return false;
  if (std::memcmp(in.data(), "wOFF", 4) != 0)
    return false;

  const uint32_t flavor = be32(in.data() + 4);
  const uint16_t num_tables = be16(in.data() + 12);
  if (num_tables == 0 || in.size() < 44 + static_cast<size_t>(num_tables) * 20)
    return false;

  struct Entry {
    uint32_t tag, offset, comp_len, orig_len, checksum;
  };
  std::vector<Entry> tables(num_tables);
  size_t total = 12 + static_cast<size_t>(num_tables) * 16;
  for (uint16_t i = 0; i < num_tables; ++i) {
    const uint8_t* p = in.data() + 44 + static_cast<size_t>(i) * 20;
    tables[i] = {be32(p), be32(p + 4), be32(p + 8), be32(p + 12), be32(p + 16)};
    const Entry& t = tables[i];
    if (t.comp_len > in.size() || t.offset > in.size() - t.comp_len)
      return false;
    if (t.comp_len > t.orig_len)
      return false;
    total += (t.orig_len + 3) & ~3u;
  }

  out.assign(total, 0);
  uint16_t entry_selector = 0;
  while ((1u << (entry_selector + 1)) <= num_tables)
    ++entry_selector;
  const uint16_t search_range =
      static_cast<uint16_t>((1u << entry_selector) * 16);
  put32(out, 0, flavor);
  put16(out, 4, num_tables);
  put16(out, 6, search_range);
  put16(out, 8, entry_selector);
  put16(out, 10, static_cast<uint16_t>(num_tables * 16 - search_range));

  size_t dst = 12 + static_cast<size_t>(num_tables) * 16;
  for (uint16_t i = 0; i < num_tables; ++i) {
    const Entry& t = tables[i];
    const size_t dir = 12 + static_cast<size_t>(i) * 16;
    put32(out, dir, t.tag);
    put32(out, dir + 4, t.checksum);
    put32(out, dir + 8, static_cast<uint32_t>(dst));
    put32(out, dir + 12, t.orig_len);

    if (dst + t.orig_len > out.size())
      return false;
    const char* src = reinterpret_cast<const char*>(in.data() + t.offset);
    if (t.comp_len == t.orig_len) {
      std::memcpy(out.data() + dst, src, t.orig_len);
    } else {
      const int n = stbi_zlib_decode_buffer(
          reinterpret_cast<char*>(out.data() + dst),
          static_cast<int>(t.orig_len), src, static_cast<int>(t.comp_len));
      if (n != static_cast<int>(t.orig_len))
        return false;
    }
    dst += (t.orig_len + 3) & ~3u;
  }
  return true;
}

bool unpack_font_bytes(const std::vector<uint8_t>& in,
                       std::vector<uint8_t>& out,
                       const char* log_prefix,
                       const std::string& label) {
  const std::string tag = log_prefix ? std::string(log_prefix) : "[RGSS]";
  const std::string who = label.empty() ? "font" : ("font " + label);
  if (in.size() >= 4 && std::memcmp(in.data(), "wOF2", 4) == 0) {
    log_bridge_write_stderr(
        (tag + " " + who +
         " is WOFF2, which is not supported (needs Brotli and transformed "
         "glyf); ship .ttf/.otf or WOFF 1.0 instead.")
            .c_str());
    return false;
  }
  if (in.size() >= 4 && std::memcmp(in.data(), "wOFF", 4) == 0) {
    if (!woff_to_sfnt(in, out)) {
      log_bridge_write_stderr(
          (tag + " " + who + ": could not unpack WOFF").c_str());
      return false;
    }
    return true;
  }
  out = in;
  return true;
}

std::shared_ptr<FontFace> load_font_memory(const uint8_t* data,
                                           size_t len,
                                           const char* log_prefix,
                                           const std::string& label) {
  auto f = std::make_shared<FontFace>();
  if (!data || len == 0)
    return f;
  const std::vector<uint8_t> raw(data, data + len);
  if (!unpack_font_bytes(raw, f->data, log_prefix, label)) {
    f->data.clear();
    return f;
  }
  const int off = stbtt_GetFontOffsetForIndex(f->data.data(), 0);
  if (off >= 0 && stbtt_InitFont(&f->info, f->data.data(), off)) {
    f->ok = true;
  } else {
    f->data.clear();
    const std::string tag = log_prefix ? std::string(log_prefix) : "[RGSS]";
    const std::string who = label.empty() ? "font" : ("font file: " + label);
    log_bridge_write_stderr((tag + " failed to load " + who).c_str());
  }
  return f;
}

std::shared_ptr<FontFace> load_font_file(const std::string& path,
                                         const char* log_prefix) {
  static std::map<std::string, std::shared_ptr<FontFace>> cache;
  if (path.empty() || is_shinonome_font_path(path))
    return std::make_shared<FontFace>();
  const auto it = cache.find(path);
  if (it != cache.end())
    return it->second;

  std::shared_ptr<FontFace> f = std::make_shared<FontFace>();
  std::FILE* fp = std::fopen(path.c_str(), "rb");
  if (fp) {
    std::fseek(fp, 0, SEEK_END);
    const long sz = std::ftell(fp);
    std::fseek(fp, 0, SEEK_SET);
    if (sz > 0) {
      std::vector<uint8_t> raw(static_cast<size_t>(sz));
      if (std::fread(raw.data(), 1, static_cast<size_t>(sz), fp) ==
          static_cast<size_t>(sz)) {
        f = load_font_memory(raw.data(), raw.size(), log_prefix, path);
      }
    }
    std::fclose(fp);
  }
  if (!f->ok && !fp) {
    const std::string tag = log_prefix ? std::string(log_prefix) : "[RGSS]";
    log_bridge_write_stderr(
        (tag + " failed to load font file: " + path).c_str());
  }
  cache[path] = f;
  return f;
}

#if !defined(MAIX_BUILD)

std::string pick_font_in_dir(const std::string& dir,
                             const std::string& preferred) {
  DIR* d = opendir(dir.c_str());
  if (!d)
    return "";
  std::string sfnt, woff, picked;
  while (dirent* e = readdir(d)) {
    const std::string name = e->d_name;
    if (picked.empty() && !preferred.empty() && name == preferred)
      picked = dir + "/" + name;
    const std::string ext = lower_ext(name);
    if (sfnt.empty() && (ext == ".ttf" || ext == ".otf" || ext == ".ttc"))
      sfnt = dir + "/" + name;
    else if (woff.empty() && ext == ".woff")
      woff = dir + "/" + name;
  }
  closedir(d);
  if (!picked.empty())
    return picked;
  if (!sfnt.empty())
    return sfnt;
  return woff;
}

std::string find_font_in_dirs(const std::string* dirs,
                              size_t n_dirs,
                              const std::string& family_name) {
  const std::string want = font_key(family_name);
  std::string first_any, partial;
  for (size_t idx = 0; idx < n_dirs; ++idx) {
    const std::string& dir = dirs[idx];
    if (dir.empty())
      continue;
    DIR* d = opendir(dir.c_str());
    if (!d)
      continue;
    while (dirent* e = readdir(d)) {
      const std::string fn = e->d_name;
      if (!has_font_ext(fn, true))
        continue;
      const std::string full = dir + "/" + fn;
      if (first_any.empty())
        first_any = full;
      if (want.empty())
        continue;
      const size_t dot = fn.rfind('.');
      const std::string stem =
          font_key(dot == std::string::npos ? fn : fn.substr(0, dot));
      if (stem == want) {
        closedir(d);
        return full;
      }
      if (partial.empty() && stem.find(want) != std::string::npos)
        partial = full;
    }
    closedir(d);
  }
  return partial.empty() ? first_any : partial;
}

#else  // MAIX_BUILD

std::string pick_font_in_dir(const std::string&, const std::string&) {
  return "";
}

std::string find_font_in_dirs(const std::string*, size_t, const std::string&) {
  return "";
}

#endif  // !defined(MAIX_BUILD)

void font_vmetrics(const FontFace& f,
                   double px,
                   float& scale,
                   double& ascent,
                   double& descent) {
  scale = stbtt_ScaleForMappingEmToPixels(&f.info, static_cast<float>(px));
  int asc = 0, desc = 0, gap = 0;
  stbtt_GetFontVMetrics(&f.info, &asc, &desc, &gap);
  ascent = scale * asc;
  descent = scale * desc;
}

double measure_font_width(const FontFace& f,
                          std::string_view s,
                          double px,
                          bool pgothic) {
  const float scale =
      stbtt_ScaleForMappingEmToPixels(&f.info, static_cast<float>(px));
  const auto* bytes = reinterpret_cast<const unsigned char*>(s.data());
  const size_t n = s.size();
  double w = 0;
  int prev = 0;
  for (size_t i = 0; i < n;) {
    const uint32_t cp = utf8_next(bytes, n, i);
    if (prev)
      w += scale *
           stbtt_GetCodepointKernAdvance(&f.info, prev, static_cast<int>(cp));
    w += glyph_place(f, cp, scale, px, pgothic).advance;
    prev = static_cast<int>(cp);
  }
  return w;
}

void measure_font_box(const FontFace& f,
                      std::string_view s,
                      double px,
                      int& width,
                      int& height,
                      bool pgothic) {
  float scale = 0;
  double asc = 0, desc = 0;
  font_vmetrics(f, px, scale, asc, desc);
  width = static_cast<int>(std::lround(measure_font_width(f, s, px, pgothic)));
  height = static_cast<int>(std::lround(asc - desc));
}

bool smoke_test_font(const std::string& in,
                     int codepoint,
                     double pixel,
                     int* gw,
                     int* gh,
                     int* ink) {
  auto f = load_font_memory(reinterpret_cast<const uint8_t*>(in.data()),
                            in.size(), "[MV]");
  if (!f || !f->ok)
    return false;
  const float scale =
      stbtt_ScaleForMappingEmToPixels(&f->info, static_cast<float>(pixel));
  int gxoff = 0, gyoff = 0;
  uint8_t* bmp = stbtt_GetCodepointBitmap(&f->info, scale, scale, codepoint, gw,
                                          gh, &gxoff, &gyoff);
  *ink = 0;
  if (bmp) {
    const size_t n = static_cast<size_t>(*gw) * static_cast<size_t>(*gh);
    for (size_t i = 0; i < n; ++i)
      if (bmp[i])
        ++*ink;
    stbtt_FreeBitmap(bmp, nullptr);
  }
  return true;
}

// The advance of `c` in MS PGothic in sixteenths of an em, or 0 where the
// stand-in font keeps its own (Latin, and kanji, which are one em in both).
int pgothic_sixteenths(uint32_t c) {
  static const char kana[] =  // U+3000..U+30FF
      "bbbggggg8888888888gg88gggggggggggggggggggggggggg"
      "gggggggggggggggggcfdfabcedfggee9dfgdececcfgggfff"
      "feedffeeceefggggggfffgggggggggegggdegegcedcegeeg"
      "ggefggggggg88cbggceadcfcedfdfffdfffdeggeeeffgdec"
      "fffcefefabffdfbgggceedeeffffffebgcedgdfacdcgeecf"
      "ggdefccgggg8fccg";
  static const char forms[] =  // U+FF00..U+FF9F
      "gggggggg88ggbgbgbbbbbbbbbb88gggggbdccbacc4acbfcd"
      "bdccacbgaaa8g88g89a9a959a44a4faaaa695a8c8888g8gg"
      "g7777798888888888a9aaa9a9a9b9aa99a9a7aa9a8a89aaa"
      "7b8aba898b999944";
  const char digit = c >= 0x3000 && c <= 0x30ff   ? kana[c - 0x3000]
                     : c >= 0xff00 && c <= 0xff9f ? forms[c - 0xff00]
                     : c >= 0x2018 && c <= 0x201d ? '8'
                                                  : '0';
  return digit <= '9' ? digit - '0' : digit - 'a' + 10;
}

}  // namespace rgss

GlyphPlace glyph_place(const FontFace& f,
                       uint32_t c,
                       float scale,
                       double px,
                       bool pgothic) {
  int adv = 0, lsb = 0;
  stbtt_GetCodepointHMetrics(&f.info, static_cast<int>(c), &adv, &lsb);
  GlyphPlace p{scale * adv, scale, 0};
  const int sixteenths = pgothic ? pgothic_sixteenths(c) : 0;
  if (sixteenths == 0)
    return p;
  const double full = p.advance;
  p.advance = px * sixteenths / 16;
  int x0 = 0, y0 = 0, x1 = 0, y1 = 0;
  if (!stbtt_GetCodepointBox(&f.info, static_cast<int>(c), &x0, &y0, &x1,
                             &y1) ||
      x1 <= x0)
    return p;
  double ink = scale * (x1 - x0);
  const double left =
      full > ink ? std::clamp(scale * x0 / (full - ink), 0.0, 1.0) : 0.5;
  const double room = p.advance * 15 / 16;
  if (ink > room) {
    p.scale_x = static_cast<float>(scale * room / ink);
    ink = room;
  }
  p.shift = left * (p.advance - ink) - p.scale_x * x0;
  return p;
}
rgss

#endif  // !defined(WIO_TERMINAL)

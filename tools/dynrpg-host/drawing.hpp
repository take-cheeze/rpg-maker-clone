// RPG_RT's 8-bit images and the 16-bit canvas a plugin draws them on, shared by
// dynrpg-host and dynrpg-emu. `Memory` is the plugin's: read, write, alloc
// (zeroed) and free.
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#define STB_IMAGE_IMPLEMENTATION
#define STB_IMAGE_STATIC
#define STBI_ONLY_PNG
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-function"
#pragma GCC diagnostic ignored "-Wsign-compare"
#include "../../3rd/stb/stb_image.h"
#pragma GCC diagnostic pop

const int SCREEN_WIDTH = 320, SCREEN_HEIGHT = 240;

// An image file's palette indices, top row first, and its colours as
// 0x00BBGGRR. RPG_RT reads 8-bit BMP and PNG, and its own XYZ.
struct Picture {
  int width = 0, height = 0;
  std::vector<uint8_t> pixels;
  uint32_t palette[256] = {};
};

namespace picture_file {

inline uint32_t little(const std::string& s, size_t at, int bytes) {
  uint32_t value = 0;
  for (int i = 0; i < bytes && at + i < s.size(); ++i)
    value |= uint32_t(uint8_t(s[at + i])) << (8 * i);
  return value;
}

inline uint32_t big(const std::string& s, size_t at) {
  const uint32_t v = little(s, at, 4);
  return v << 24 | (v & 0xFF00) << 8 | (v >> 8 & 0xFF00) | v >> 24;
}

inline uint32_t color(const std::string& s, size_t at) {
  return little(s, at, 3);
}

inline bool resize(Picture& p, uint32_t width, uint32_t height) {
  if (!width || !height || width > 8192 || height > 8192)
    return false;
  p.width = width;
  p.height = height;
  p.pixels.assign(size_t(width) * height, 0);
  return true;
}

inline bool inflated(const std::string& data, std::string& out) {
  int size = 0;
  char* raw = stbi_zlib_decode_malloc(data.data(), int(data.size()), &size);
  if (!raw)
    return false;
  out.assign(raw, size);
  stbi_image_free(raw);
  return true;
}

// The `bits`-wide index at column `x` of a packed row.
inline uint8_t index_at(const uint8_t* row, int x, int bits) {
  return row[x * bits / 8] >> (8 - bits - x * bits % 8) & ((1 << bits) - 1);
}

inline bool read_png(const std::string& s, Picture& p) {
  if (s.size() < 33 || !resize(p, big(s, 16), big(s, 20)))
    return false;
  const int bits = uint8_t(s[24]);
  if (s[25] != 3 || s[28] || (bits != 1 && bits != 2 && bits != 4 && bits != 8))
    return false;  // not indexed, or interlaced
  std::string packed, raw;
  for (size_t at = 8; at + 12 <= s.size();) {
    const uint32_t size = big(s, at);
    if (size > s.size() - at - 12)
      return false;
    if (!s.compare(at + 4, 4, "IDAT"))
      packed.append(s, at + 8, size);
    else if (!s.compare(at + 4, 4, "PLTE"))
      for (uint32_t i = 0; i < size / 3 && i < 256; ++i)
        p.palette[i] = color(s, at + 8 + 3 * i);
    at += 12 + size;
  }
  const size_t stride = (size_t(p.width) * bits + 7) / 8;
  if (!inflated(packed, raw) || raw.size() < (stride + 1) * p.height)
    return false;
  std::vector<uint8_t> above(stride), row(stride);
  for (int y = 0; y < p.height; ++y) {
    const uint8_t* in =
        reinterpret_cast<const uint8_t*>(raw.data()) + y * (stride + 1);
    for (size_t i = 0; i < stride; ++i) {
      const int a = i ? row[i - 1] : 0, b = above[i], c = i ? above[i - 1] : 0;
      const int pa = abs(b - c), pb = abs(a - c), pc = abs(a + b - 2 * c);
      const int guess = in[0] == 1   ? a
                        : in[0] == 2 ? b
                        : in[0] == 3 ? (a + b) / 2
                        : in[0] == 4 ? (pa <= pb && pa <= pc ? a
                                        : pb <= pc           ? b
                                                             : c)
                                     : 0;
      row[i] = in[1 + i] + guess;
    }
    for (int x = 0; x < p.width; ++x)
      p.pixels[size_t(y) * p.width + x] = index_at(row.data(), x, bits);
    above = row;
  }
  return true;
}

inline bool read_xyz(const std::string& s, Picture& p) {
  std::string raw;
  if (s.size() < 8 || !resize(p, little(s, 4, 2), little(s, 6, 2)) ||
      !inflated(s.substr(8), raw) || raw.size() < 768 + p.pixels.size())
    return false;
  for (int i = 0; i < 256; ++i)
    p.palette[i] = color(raw, 3 * i);
  memcpy(p.pixels.data(), raw.data() + 768, p.pixels.size());
  return true;
}

inline bool read_bmp(const std::string& s, Picture& p) {
  if (s.size() < 54)
    return false;
  const uint32_t start = little(s, 10, 4), header = little(s, 14, 4);
  const int height = int(little(s, 22, 4)), bits = int(little(s, 28, 2));
  if ((bits != 1 && bits != 4 && bits != 8) || little(s, 30, 4) ||
      header < 40 || header > s.size() - 14 ||
      !resize(p, little(s, 18, 4), height < 0 ? -height : height))
    return false;
  const size_t stride = (size_t(p.width) * bits + 31) / 32 * 4;
  if (start > s.size() || (s.size() - start) / stride < size_t(p.height))
    return false;
  uint32_t colors = little(s, 46, 4);
  if (!colors || colors > (1u << bits))
    colors = 1u << bits;
  for (uint32_t i = 0; i < colors; ++i) {
    const uint32_t c = color(s, 14 + header + 4 * i);
    p.palette[i] = c >> 16 | (c & 0xFF00) | (c & 0xFF) << 16;
  }
  for (int y = 0; y < p.height; ++y) {
    const uint8_t* row = reinterpret_cast<const uint8_t*>(s.data()) + start +
                         stride * (height < 0 ? y : p.height - 1 - y);
    for (int x = 0; x < p.width; ++x)
      p.pixels[size_t(y) * p.width + x] = index_at(row, x, bits);
  }
  return true;
}

}  // namespace picture_file

inline bool read_picture(const std::string& path, Picture& p) {
  std::string s;
  FILE* file = fopen(path.c_str(), "rb");
  if (!file)
    return false;
  char buffer[4096];
  while (const size_t n = fread(buffer, 1, sizeof(buffer), file))
    s.append(buffer, n);
  fclose(file);
  if (!s.compare(0, 8, "\x89PNG\r\n\x1A\n"))
    return picture_file::read_png(s, p);
  if (!s.compare(0, 4, "XYZ1"))
    return picture_file::read_xyz(s, p);
  return !s.compare(0, 2, "BM") && picture_file::read_bmp(s, p);
}

// The canvas's pixels: 5 bits red, 6 green, 5 blue.
inline uint16_t to_565(uint32_t color) {
  return (color & 0xF8) << 8 | (color & 0xFC00) >> 5 | (color & 0xF80000) >> 19;
}

inline uint16_t mix_565(uint16_t over, uint16_t under, int alpha) {
  uint16_t out = 0;
  for (int mask : {0xF800, 0x07E0, 0x001F})
    out |=
        ((over & mask) * alpha + (under & mask) * (255 - alpha)) / 255 & mask;
  return out;
}

struct Rect {
  int left, top, right, bottom;
};

// text.hpp
inline void draw_text(const std::vector<uint8_t>& system,
                      std::vector<uint8_t>& image,
                      int width,
                      int height,
                      int x,
                      int y,
                      const std::string& text,
                      int color);

// One of RPG::ColorControl's effects: 100 in each field leaves a color be.
struct Tone {
  int red, green, blue, chroma;
};

inline int toned(int value, int tone) {
  return tone <= 100
             ? value * (tone < 0 ? 0 : tone) / 100
             : 255 - (255 - value) * (200 - (tone > 200 ? 200 : tone)) / 100;
}

inline uint32_t toned(uint32_t color, const Tone& tone) {
  int c[] = {int(color & 255), int(color >> 8 & 255), int(color >> 16 & 255)};
  const int gray = (c[0] + c[1] + c[2]) / 3;
  const int by[] = {tone.red, tone.green, tone.blue};
  for (int i = 0; i < 3; ++i) {
    c[i] = gray + (c[i] - gray) * tone.chroma / 100;
    c[i] = toned(c[i] < 0 ? 0 : c[i] > 255 ? 255 : c[i], by[i]);
  }
  return c[0] | c[1] << 8 | c[2] << 16;
}

template <class Memory>
class Drawing {
 public:
  explicit Drawing(Memory& memory) : m(memory) {}

  // Puts a canvas into the zeroed RPG::Screen at `screen`.
  void build(uint32_t screen) {
    pixels_ = m.alloc(BYTES);
    canvas_ = m.alloc(16);
    // Bottom row first, as RPG_RT's bitmap is.
    put<int>(canvas_ + 8, -2 * SCREEN_WIDTH);
    put<int>(canvas_ + 12, 100);  // brightness
    put<uint32_t>(screen + 0x40, canvas_);
    const double wait = 1000.0 / 60;
    m.write(screen + 0xC0, &wait, sizeof(wait));
    put<int>(screen + 0xC8, 60);
  }

  // RPG::System::systemGraphic, whose images system_graphic() fills.
  uint32_t build_system() {
    graphic_ = m.alloc(0x40);
    for (uint32_t at : SYSTEM_IMAGES)
      put<uint32_t>(graphic_ + at, create());
    put<uint32_t>(graphic_ + 0x8, create());  // the glyphs of ExFont
    return graphic_;
  }

  // The game's System (0) or System2 (1) graphic from now on.
  void system_graphic(int which, const std::string& name) {
    const uint32_t image =
        get<uint32_t>(graphic_ + SYSTEM_IMAGES[which ? 1 : 0]);
    for (const char* type : {".png", ".bmp", ".xyz"})
      if (load(image, (which ? "System2/" : "System/") + name + type))
        return;
    release(image);
  }

  // Whether a plugin has drawn on the canvas or asked for its pixels.
  bool used() const { return used_; }

  // The game's screen for the next frame, top row first, 4 hex digits a pixel.
  void show(const char* hex) {
    sent_.resize(SCREEN_WIDTH * SCREEN_HEIGHT);
    read_pixels(hex, sent_.data(), sent_.size());
    put_screen();
  }

  // The same as the last one but for these rows, as "y hex" one after another.
  void show_rows(const char* rows) {
    sent_.resize(SCREEN_WIDTH * SCREEN_HEIGHT);
    while (*rows) {
      char* hex;
      const unsigned long y = strtoul(rows, &hex, 10);
      if (hex == rows || y >= unsigned(SCREEN_HEIGHT))
        break;
      rows = read_pixels(hex + (*hex == ' '), &sent_[y * SCREEN_WIDTH],
                         SCREEN_WIDTH);
    }
    put_screen();
  }

  // The runs of pixels drawn since show(), as "y x hex" lines; none without it.
  std::vector<std::string> drawn() {
    std::vector<std::string> lines;
    if (!shown_)
      return lines;
    uint16_t now[SCREEN_WIDTH];
    for (int y = 0; y < SCREEN_HEIGHT; ++y) {
      const uint16_t* was = &sent_[size_t(y) * SCREEN_WIDTH];
      m.read(row(y), now, sizeof(now));
      if (!memcmp(now, was, sizeof(now)))
        continue;
      for (int x = 0; x < SCREEN_WIDTH; ++x) {
        if (now[x] == was[x])
          continue;
        char text[32];
        snprintf(text, sizeof(text), "%d %d ", y, x);
        std::string line = text;
        for (; x < SCREEN_WIDTH && now[x] != was[x]; ++x)
          for (int shift = 12; shift >= 0; shift -= 4)
            line.push_back("0123456789abcdef"[now[x] >> shift & 15]);
        lines.push_back(line);
      }
    }
    shown_ = false;
    return lines;
  }

  // The routines of RPG_RT behind RPG::Image and RPG::Canvas: the first three
  // arguments in registers, the others on the stack, last one first. False if
  // `address` is another's.
  bool call(uint32_t address,
            uint32_t eax,
            uint32_t edx,
            uint32_t ecx,
            const uint32_t* stack,
            uint32_t& result) {
    switch (address) {
      case 0x466D3C:
        result = create();
        return true;
      case 0x466DB4:
        if (eax) {
          release(eax);
          m.free(get<uint32_t>(eax + CONTROLS_AT));
          m.free(eax);
        }
        return true;
      case 0x466DEC:
        init(eax, int(edx), int(ecx));
        return true;
      case 0x466E70:
        release(eax);
        return true;
      case 0x467384:
        apply_palette(eax);
        return true;
      case 0x467ABC:
        load(eax, edx, ecx & 0xFF);
        return true;
      case 0x4680CC:
        result = SCREEN_WIDTH;
        return true;
      case 0x4680D8:
        result = SCREEN_HEIGHT;
        return true;
      case 0x4683B8:
        used_ = true;
        result = row(int(edx));
        return true;
      case 0x4684C0: {
        const Rect from = get<Rect>(stack[0]);
        const int x = int(edx), y = int(ecx);
        draw(stack[1], from,
             {x, y, x + from.right - from.left, y + from.bottom - from.top});
        return true;
      }
      case 0x4688B0:
        draw(ecx, get<Rect>(stack[0]), get<Rect>(edx));
        return true;
      case 0x4892AC:
        if (eax != graphic_ || !edx || !stack[1])
          return false;
        text(edx, int(ecx), int(stack[2]), stack[1], int(stack[0]));
        return true;
      default:
        return false;
    }
  }

  // How many stack arguments call() reads for `address`.
  static int stack_arguments(uint32_t address) {
    return address == 0x4892AC   ? 3
           : address == 0x4684C0 ? 2
           : address == 0x4688B0 ? 1
                                 : 0;
  }

 private:
  // RPG::Image and the two RPG::ColorControl it points at.
  static const uint32_t PIXELS_AT = 0x4, PALETTE_AT = 0x8, APPLIED_AT = 0x408,
                        WIDTH_AT = 0x608, HEIGHT_AT = 0x60C, MASK_AT = 0x610,
                        ALPHA_AT = 0x614, RESIZE_AT = 0x618,
                        CONTROLS_AT = 0x61C, BRIGHTNESS_AT = 0x624,
                        IMAGE_SIZE = 0x628, CONTROL_SIZE = 24;
  // systemImage and system2Image of RPG::SystemGraphic.
  static constexpr uint32_t SYSTEM_IMAGES[] = {0x4, 0x18};
  static const uint32_t BYTES = 2 * SCREEN_WIDTH * SCREEN_HEIGHT;

  template <class T>
  T get(uint32_t at) {
    T value;
    m.read(at, &value, sizeof(value));
    return value;
  }
  template <class T>
  void put(uint32_t at, T value) {
    m.write(at, &value, sizeof(value));
  }

  // A row outside the canvas gets the nearest one, so a write stays in it.
  uint32_t row(int y) const {
    y = y < 0 ? 0 : y >= SCREEN_HEIGHT ? SCREEN_HEIGHT - 1 : y;
    return pixels_ + 2 * SCREEN_WIDTH * (SCREEN_HEIGHT - 1 - y);
  }

  uint32_t create() {
    const uint32_t image = m.alloc(IMAGE_SIZE),
                   controls = m.alloc(2 * CONTROL_SIZE);
    for (int i = 0; i < 2; ++i) {
      const uint32_t control = controls + i * CONTROL_SIZE;
      put<uint32_t>(control + 4, image);
      for (int field = 2; field < 6; ++field)
        put<int>(control + 4 * field, 100);
      put<uint32_t>(image + CONTROLS_AT + 4 * i, control);
    }
    put<uint8_t>(image + MASK_AT, 1);
    put<int>(image + ALPHA_AT, 255);
    put<uint8_t>(image + RESIZE_AT, 1);
    put<int>(image + BRIGHTNESS_AT, 100);
    return image;
  }

  void release(uint32_t image) {
    if (const uint32_t pixels = get<uint32_t>(image + PIXELS_AT))
      m.free(pixels);
    for (uint32_t at : {PIXELS_AT + 0, WIDTH_AT + 0, HEIGHT_AT + 0})
      put<uint32_t>(image + at, 0);
  }

  void init(uint32_t image, int width, int height) {
    release(image);
    if (width < 1 || height < 1 || width > 8192 || height > 8192)
      return;
    put<uint32_t>(image + PIXELS_AT, m.alloc(uint32_t(width) * height));
    put<int>(image + WIDTH_AT, width);
    put<int>(image + HEIGHT_AT, height);
  }

  void apply_palette(uint32_t image) {
    uint32_t palette[256];
    uint16_t applied[256];
    m.read(image + PALETTE_AT, palette, sizeof(palette));
    for (int effect = 0; effect < 2; ++effect) {
      const uint32_t control = get<uint32_t>(image + CONTROLS_AT + 4 * effect);
      if (!control)
        continue;
      const Tone tone = get<Tone>(control + 8);
      if (tone.red != 100 || tone.green != 100 || tone.blue != 100 ||
          tone.chroma != 100)
        for (uint32_t& color : palette)
          color = toned(color, tone);
    }
    for (int i = 0; i < 256; ++i)
      applied[i] = to_565(palette[i]);
    m.write(image + APPLIED_AT, applied, sizeof(applied));
    put<int>(image + BRIGHTNESS_AT, 100);
  }

  void load(uint32_t image, uint32_t name, bool complain) {
    std::string path;
    if (name)
      for (uint32_t at = name; const char c = get<char>(at); ++at)
        path.push_back(c == '\\' ? '/' : c);
    if (!load(image, path) && complain)
      printf("image: cannot load %s\n", path.c_str());
  }

  bool load(uint32_t image, const std::string& path) {
    Picture p;
    if (!read_picture(path, p))
      return false;
    if (get<uint8_t>(image + RESIZE_AT))
      init(image, p.width, p.height);
    const uint32_t pixels = get<uint32_t>(image + PIXELS_AT);
    const int width = get<int>(image + WIDTH_AT),
              height = get<int>(image + HEIGHT_AT);
    for (int y = 0; pixels && y < height && y < p.height; ++y)
      m.write(pixels + uint32_t(y) * width, &p.pixels[size_t(y) * p.width],
              width < p.width ? width : p.width);
    m.write(image + PALETTE_AT, p.palette, sizeof(p.palette));
    apply_palette(image);
    return true;
  }

  // The pixels of an image, top row first; none of one without.
  std::vector<uint8_t> pixels_of(uint32_t image) {
    const int width = get<int>(image + WIDTH_AT),
              height = get<int>(image + HEIGHT_AT);
    const uint32_t at = get<uint32_t>(image + PIXELS_AT);
    std::vector<uint8_t> pixels(
        at && width > 0 && height > 0 ? size_t(width) * height : 0);
    if (!pixels.empty())
      m.read(at, pixels.data(), pixels.size());
    return pixels;
  }

  void text(uint32_t image, int x, int y, uint32_t string, int color) {
    std::vector<uint8_t> pixels = pixels_of(image);
    const uint32_t system = get<uint32_t>(graphic_ + SYSTEM_IMAGES[0]);
    const int length = get<int>(string - 4);
    if (pixels.empty() || length < 1 || length > 10000 ||
        get<int>(system + WIDTH_AT) != 160)
      return;
    std::string chars(length, 0);
    m.read(string, &chars[0], chars.size());
    draw_text(pixels_of(system), pixels, get<int>(image + WIDTH_AT),
              get<int>(image + HEIGHT_AT), x, y, chars, color);
    m.write(get<uint32_t>(image + PIXELS_AT), pixels.data(), pixels.size());
  }

  // `from` in the image stretched over `to` on the canvas, nearest pixel.
  void draw(uint32_t image, const Rect& from, const Rect& to) {
    used_ = true;
    if (!image)
      return;
    const uint32_t pixels = get<uint32_t>(image + PIXELS_AT);
    const int width = get<int>(image + WIDTH_AT),
              height = get<int>(image + HEIGHT_AT),
              alpha = get<int>(image + ALPHA_AT);
    const bool mask = get<uint8_t>(image + MASK_AT);
    const int64_t w = int64_t(to.right) - to.left,
                  h = int64_t(to.bottom) - to.top,
                  sw = int64_t(from.right) - from.left,
                  sh = int64_t(from.bottom) - from.top;
    if (!pixels || width < 1 || w < 1 || h < 1 || sw < 1 || sh < 1 || alpha < 1)
      return;
    uint16_t colors[256], line[SCREEN_WIDTH];
    m.read(image + APPLIED_AT, colors, sizeof(colors));
    std::vector<uint8_t> source(width);
    const int x0 = to.left < 0 ? 0 : to.left,
              x1 = to.right > SCREEN_WIDTH ? SCREEN_WIDTH : to.right,
              y0 = to.top < 0 ? 0 : to.top,
              y1 = to.bottom > SCREEN_HEIGHT ? SCREEN_HEIGHT : to.bottom;
    for (int y = y0; y < y1; ++y) {
      const int64_t sy = from.top + (int64_t(y) - to.top) * sh / h;
      if (sy < 0 || sy >= height || x0 >= x1)
        continue;
      m.read(pixels + uint32_t(sy) * width, source.data(), width);
      m.read(row(y), line, sizeof(line));
      for (int x = x0; x < x1; ++x) {
        const int64_t sx = from.left + (int64_t(x) - to.left) * sw / w;
        if (sx < 0 || sx >= width || (mask && !source[sx]))
          continue;
        line[x] = alpha >= 255 ? colors[source[sx]]
                               : mix_565(colors[source[sx]], line[x], alpha);
      }
      m.write(row(y), line, sizeof(line));
    }
  }

  Memory& m;
  uint32_t canvas_ = 0, pixels_ = 0, graphic_ = 0;
  // Up to `count` pixels; returns where their digits end.
  static const char* read_pixels(const char* hex,
                                 uint16_t* pixels,
                                 size_t count) {
    for (; count; --count, ++pixels) {
      *pixels = 0;
      for (int i = 0; i < 4 && *hex > ' '; ++i, ++hex)
        *pixels =
            *pixels << 4 | (*hex <= '9' ? *hex - '0' : (*hex | 32) - 'a' + 10);
    }
    return hex;
  }

  void put_screen() {
    for (int y = 0; y < SCREEN_HEIGHT; ++y)
      m.write(row(y), &sent_[size_t(y) * SCREEN_WIDTH], 2 * SCREEN_WIDTH);
    shown_ = true;
  }

  bool used_ = false;
  std::vector<uint16_t> sent_;  // the game's screen, without the plugins' part
  bool shown_ = false;          // it is this frame's
};

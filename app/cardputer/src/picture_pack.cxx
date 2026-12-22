// See picture_pack.h. The decoding follows include/rgss_indexed_decode.hxx
// (load_png_indexed, load_xyz_indexed): the same files are taken, to the same
// indices, palettes and channel counts.

#include "picture_pack.h"

#ifndef ESP_PLATFORM
#include <dirent.h>
#endif
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#include <algorithm>
#include <string>
#include <vector>

#ifdef ESP_PLATFORM
#include "cardputer_sd.h"
#include "ff.h"
#endif

namespace {

const char* const kDirs[] = {"System",   "Title",    "ChipSet", "FaceSet",
                             "CharSet",  "GameOver", "Battle",  "Monster",
                             "Backdrop", "Picture",  "Panorama"};
constexpr uint32_t kWindow = 32768;
constexpr size_t kEntry = 32;

struct Entry {
  std::string path;  // relative to the game folder
  uint32_t size, time;
};

// The regular files in game_dir/rel and below, with their sizes and times; only
// the files themselves for the game folder (rel empty).
void list(const std::string& root,
          const std::string& rel,
          std::vector<Entry>* out) {
  const std::string dir_path = rel.empty() ? root : root + "/" + rel;
#ifdef ESP_PLATFORM
  // FatFs's own listing carries them; a stat() per file searches the directory
  // again, half a minute for a game's thousand.
  FF_DIR dir;
  FILINFO info;
  const std::string drive = "0:" + dir_path.substr(strlen(kCardMount));
  if (f_opendir(&dir, drive.c_str()) != FR_OK)
    return;  // a game need not have every folder
  while (f_readdir(&dir, &info) == FR_OK && info.fname[0]) {
    if (info.fname[0] == '.')
      continue;
    const std::string path = rel.empty() ? info.fname : rel + "/" + info.fname;
    if (info.fattrib & AM_DIR) {
      if (!rel.empty())
        list(root, path, out);
    } else {
      out->push_back({path, uint32_t(info.fsize),
                      (uint32_t(info.fdate) << 16) | info.ftime});
    }
  }
  f_closedir(&dir);
#else
  DIR* dir = opendir(dir_path.c_str());
  if (!dir)
    return;  // a game need not have every folder
  while (dirent* e = readdir(dir)) {
    if (e->d_name[0] == '.')
      continue;
    const std::string path = rel.empty() ? e->d_name : rel + "/" + e->d_name;
    struct stat st = {};
    if (stat((root + "/" + path).c_str(), &st) != 0)
      continue;
    if (S_ISDIR(st.st_mode)) {
      if (!rel.empty())
        list(root, path, out);
    } else {
      out->push_back({path, uint32_t(st.st_size), uint32_t(st.st_mtime)});
    }
  }
  closedir(dir);
#endif
}

bool by_path(const Entry& a, const Entry& b) {
  return a.path < b.path;
}

std::vector<Entry> pictures(const char* game_dir) {
  std::vector<Entry> out;
  for (const char* dir : kDirs)
    list(game_dir, dir, &out);
  std::sort(out.begin(), out.end(), by_path);
  return out;
}

uint32_t fnv(uint32_t h, const void* data, size_t n) {
  const uint8_t* p = static_cast<const uint8_t*>(data);
  for (size_t i = 0; i < n; ++i)
    h = (h ^ p[i]) * 16777619u;
  return h;
}

void put_u32(uint8_t* p, uint32_t v) {
  for (int i = 0; i < 4; ++i)
    p[i] = v >> (8 * i);
}

uint32_t be32(const uint8_t* p) {
  return (uint32_t(p[0]) << 24) | (p[1] << 16) | (p[2] << 8) | p[3];
}

// The compressed bytes: the rest of the file (XYZ), or one IDAT chunk after
// another (PNG).
struct Input {
  FILE* f;
  bool png;
  uint32_t left = 0;  // of the current chunk
  uint8_t buf[2048];
  size_t at = 0, end = 0;
  bool eof = false;

  int next() {
    if (at == end) {
      if (png && !left) {
        // The chunk's CRC, then the next header.
        uint8_t h[12];
        if (fread(h, 1, 12, f) != 12 || memcmp(h + 8, "IDAT", 4) != 0) {
          eof = true;
          return 0;
        }
        left = be32(h + 4);
        return next();
      }
      const size_t want = png && left < sizeof(buf) ? left : sizeof(buf);
      end = fread(buf, 1, want, f);
      at = 0;
      if (!end) {
        eof = true;
        return 0;
      }
      if (png)
        left -= end;
    }
    return buf[at++];
  }
};

// Where the inflated bytes go: an XYZ's palette, then filtered (PNG) or plain
// (XYZ) rows, each written out as one index a pixel.
struct Rows {
  FILE* out;
  int w, h, depth, colours;
  bool png;
  uint8_t* pal768 = nullptr;
  size_t pal_left = 0;
  std::vector<uint8_t> cur, prev, px;
  size_t fill = 0;
  int y = 0;
  bool bad = false;

  void begin() {
    const size_t rowbytes = (size_t(w) * depth + 7) / 8;
    cur.assign(rowbytes + (png ? 1 : 0), 0);
    prev.assign(cur.size(), 0);
    px.resize(w);
  }
  bool done() const { return y == h || bad; }

  void put(uint8_t v) {
    if (pal_left) {
      pal768[768 - pal_left--] = v;
      return;
    }
    if (done())
      return;  // trailing bytes are ignored
    cur[fill++] = v;
    if (fill == cur.size())
      row();
  }

  void row() {
    fill = 0;
    const uint8_t* src = cur.data();
    if (png) {
      const int filter = cur[0];
      uint8_t* c = cur.data() + 1;
      const uint8_t* p = prev.data() + 1;
      for (size_t x = 0; x + 1 < cur.size(); ++x) {
        const int a = x ? c[x - 1] : 0, b = p[x], cc = x ? p[x - 1] : 0;
        switch (filter) {
          case 1:
            c[x] += a;
            break;
          case 2:
            c[x] += b;
            break;
          case 3:
            c[x] += (a + b) >> 1;
            break;
          case 4: {
            const int q = a + b - cc, pa = q > a ? q - a : a - q,
                      pb = q > b ? q - b : b - q, pc = q > cc ? q - cc : cc - q;
            c[x] += (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : cc);
            break;
          }
          default:
            break;
        }
      }
      src = c;
    }
    const int per = 8 / depth, mask = (1 << depth) - 1;
    for (int x = 0; x < w; ++x) {
      px[x] = (src[x / per] >> ((per - 1 - x % per) * depth)) & mask;
      if (px[x] >= colours)
        bad = true;
    }
    if (fwrite(px.data(), 1, w, out) != size_t(w))
      bad = true;
    if (png)
      cur.swap(prev);
    ++y;
  }
};

// Deflate (RFC 1951). As the runtime's tolerant PNG fallback, a distance
// reaching before the start reads zeros; `early` records that one did.
struct Huff {
  int16_t count[16];
  int16_t symbol[288];
  void build(const uint8_t* len, int n) {
    memset(count, 0, sizeof(count));
    for (int i = 0; i < n; ++i)
      ++count[len[i]];
    count[0] = 0;
    int16_t offs[16];
    offs[1] = 0;
    for (int l = 1; l < 15; ++l)
      offs[l + 1] = offs[l] + count[l];
    for (int i = 0; i < n; ++i)
      if (len[i])
        symbol[offs[len[i]]++] = i;
  }
};

struct Inflater {
  Input in;
  Rows rows;
  uint32_t bits = 0;
  int nbits = 0;
  uint8_t window[kWindow];
  uint32_t total = 0;
  bool early = false;
  Huff lit, dist;

  int get(int n) {
    while (nbits < n) {
      bits |= uint32_t(in.next()) << nbits;
      nbits += 8;
    }
    const int v = bits & ((1u << n) - 1);
    bits >>= n;
    nbits -= n;
    return v;
  }

  int decode(const Huff& h) {
    int code = 0, first = 0, index = 0;
    for (int len = 1; len <= 15; ++len) {
      code |= get(1);
      const int count = h.count[len];
      if (code - count < first)
        return h.symbol[index + (code - first)];
      index += count;
      first = (first + count) << 1;
      code <<= 1;
    }
    return -1;
  }

  void emit(uint8_t v) {
    window[total++ % kWindow] = v;
    rows.put(v);
  }

  bool tables(int type) {
    uint8_t len[288 + 32] = {};
    if (type == 1) {
      for (int i = 0; i < 288; ++i)
        len[i] = i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8;
      lit.build(len, 288);
      memset(len, 5, 30);
      dist.build(len, 30);
      return true;
    }
    static const uint8_t order[19] = {16, 17, 18, 0, 8,  7, 9,  6, 10, 5,
                                      11, 4,  12, 3, 13, 2, 14, 1, 15};
    const int nlit = get(5) + 257, ndist = get(5) + 1, ncode = get(4) + 4;
    for (int i = 0; i < ncode; ++i)
      len[order[i]] = get(3);
    lit.build(len, 19);
    memset(len, 0, sizeof(len));
    for (int n = 0; n < nlit + ndist;) {
      const int s = decode(lit);
      if (s < 0 || in.eof || (s == 16 && !n))
        return false;
      if (s < 16) {
        len[n++] = s;
        continue;
      }
      const uint8_t v = s == 16 ? len[n - 1] : 0;
      int r = s == 16 ? get(2) + 3 : s == 17 ? get(3) + 3 : get(7) + 11;
      while (r-- && n < nlit + ndist)
        len[n++] = v;
    }
    uint8_t d[32] = {};
    memcpy(d, len + nlit, ndist);
    dist.build(d, ndist);
    lit.build(len, nlit);
    return true;
  }

  // True once every row has been produced.
  bool run() {
    static const uint16_t lbase[29] = {
        3,  4,  5,  6,  7,  8,  9,  10, 11,  13,  15,  17,  19,  23, 27,
        31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258};
    static const uint16_t dbase[30] = {
        1,    2,    3,    4,    5,    7,    9,    13,    17,    25,
        33,   49,   65,   97,   129,  193,  257,  385,   513,   769,
        1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577};
    for (bool last = false; !last && !rows.done();) {
      last = get(1);
      const int type = get(2);
      if (type == 0) {
        bits = 0;
        nbits = 0;
        int n = get(16);
        get(16);
        while (n-- && !in.eof)
          emit(get(8));
      } else if (type == 3 || !tables(type)) {
        return false;
      } else {
        for (;;) {
          int s = decode(lit);
          if (s < 0 || in.eof)
            return false;
          if (s == 256 || rows.done())
            break;
          if (s < 256) {
            emit(s);
            continue;
          }
          s -= 257;
          if (s >= 29)
            return false;
          int len = lbase[s] + (s < 8 || s == 28 ? 0 : get((s - 4) / 4));
          const int ds = decode(dist);
          if (ds < 0 || ds >= 30)
            return false;
          const uint32_t back = dbase[ds] + (ds < 4 ? 0 : get((ds - 2) / 2));
          while (len--) {
            if (back > total) {
              early = true;
              emit(0);
            } else {
              emit(window[(total - back) % kWindow]);
            }
          }
        }
      }
      if (in.eof)
        return false;
    }
    return rows.y == rows.h && !rows.bad;
  }
};

struct Picture {
  uint32_t w, h;
  uint8_t pal[2][1024];  // without and with the colour key
  uint8_t bpp[2];
};

void palette(Picture* p,
             const uint8_t* rgb,
             int colours,
             const uint8_t* trns,
             int ntrns) {
  memset(p->pal, 0, sizeof(p->pal));
  for (int t = 0; t < 2; ++t)
    for (int k = 0; k < colours; ++k) {
      uint8_t* e = p->pal[t] + k * 4;
      e[0] = rgb[k * 3 + 2];
      e[1] = rgb[k * 3 + 1];
      e[2] = rgb[k * 3];
      e[3] = k < ntrns ? trns[k] : (t && !k) ? 0 : 255;
    }
}

// Reads a PNG's chunks up to the first IDAT's data.
bool png_header(FILE* f,
                Picture* p,
                int* depth,
                int* colours,
                uint8_t* rgb,
                uint8_t* trns,
                int* ntrns,
                uint32_t* idat) {
  uint8_t h[8], ihdr[13];
  if (fread(h, 1, 8, f) != 8 || be32(h) != 13 || memcmp(h + 4, "IHDR", 4) ||
      fread(ihdr, 1, 13, f) != 13 || fseek(f, 4, SEEK_CUR))
    return false;
  p->w = be32(ihdr);
  p->h = be32(ihdr + 4);
  *depth = ihdr[8];
  if (ihdr[9] != 3 || ihdr[10] || ihdr[11] || ihdr[12] ||
      (*depth != 1 && *depth != 2 && *depth != 4 && *depth != 8))
    return false;
  *colours = 0;
  *ntrns = 0;
  for (;;) {
    if (fread(h, 1, 8, f) != 8)
      return false;
    const uint32_t len = be32(h);
    const char* type = reinterpret_cast<const char*>(h + 4);
    if (!memcmp(type, "PLTE", 4)) {
      if (*colours || !len || len > 768 || len % 3 ||
          fread(rgb, 1, len, f) != len || fseek(f, 4, SEEK_CUR))
        return false;
      *colours = len / 3;
    } else if (!memcmp(type, "tRNS", 4)) {
      if (*ntrns || !*colours || len > uint32_t(*colours) ||
          fread(trns, 1, len, f) != len || fseek(f, 4, SEEK_CUR))
        return false;
      *ntrns = len;
    } else if (!memcmp(type, "IDAT", 4)) {
      *idat = len;
      return *colours > 0;
    } else if (!(type[0] & 0x20) || !memcmp(type, "CgBI", 4) ||
               fseek(f, long(len) + 4, SEEK_CUR)) {
      return false;
    }
  }
}

// Appends the picture's indices to `out`; false when it is not a palette image.
bool convert(Inflater* z, const std::string& path, FILE* out, Picture* p) {
  FILE* f = fopen(path.c_str(), "rb");
  if (!f) {
    fprintf(stderr, "[Cardputer] cannot open %s\n", path.c_str());
    return false;
  }
  uint8_t magic[8], rgb[768], trns[256];
  int depth = 8, colours = 256, ntrns = 0;
  uint32_t idat = 0;
  bool png = false, ok = fread(magic, 1, 8, f) == 8;
  if (ok && !memcmp(magic, "\x89PNG\r\n\x1a\n", 8)) {
    png = true;
    ok = png_header(f, p, &depth, &colours, rgb, trns, &ntrns, &idat);
  } else if (ok && !memcmp(magic, "XYZ1", 4)) {
    p->w = magic[4] | (magic[5] << 8);
    p->h = magic[6] | (magic[7] << 8);
  } else {
    ok = false;
  }
  ok = ok && p->w > 0 && p->h > 0 && p->w <= 4096 && p->h <= 4096;
  if (ok) {
    z->in = Input{f, png, idat, {}, 0, 0, false};
    z->rows = Rows{out, int(p->w),       int(p->h), depth, colours, png,
                   rgb, png ? 0u : 768u, {},        {},    {}};
    z->rows.begin();
    z->bits = 0;
    z->nbits = 0;
    z->total = 0;
    z->early = false;
    // The zlib header, which a few writers leave out.
    const int a = z->in.next(), b = z->in.next();
    if (!((a & 0x0F) == 8 && ((a << 8 | b) % 31) == 0)) {
      z->bits = a | (b << 8);
      z->nbits = 16;
    }
    ok = z->run();
  }
  fclose(f);
  if (!ok)
    return false;
  palette(p, rgb, colours, trns, ntrns);
  for (int t = 0; t < 2; ++t)
    p->bpp[t] = !png || t || ntrns || z->early ? 4 : 3;
  return true;
}

// Zero-fills to the next multiple of 16 and returns that offset.
long align(FILE* f) {
  static const uint8_t zero[16] = {};
  const long at = ftell(f);
  const long pad = (16 - at % 16) % 16;
  fwrite(zero, 1, pad, f);
  return at + pad;
}

}  // namespace

uint32_t picture_pack_signature(const char* game_dir) {
  std::vector<Entry> files = pictures(game_dir);
  std::vector<Entry> top;
  list(game_dir, "", &top);
  std::sort(top.begin(), top.end(), by_path);
  for (const Entry& e : top) {
    const char* dot = strrchr(e.path.c_str(), '.');
    if (dot && (!strcasecmp(dot, ".ldb") || !strcasecmp(dot, ".lmt") ||
                !strcasecmp(dot, ".lmu")))
      files.push_back(e);
  }
  uint32_t h = 2166136261u;
  for (const Entry& e : files) {
    const uint32_t meta[2] = {e.size, e.time};
    h = fnv(fnv(h, e.path.c_str(), e.path.size() + 1), meta, sizeof(meta));
  }
  return h;
}

bool picture_pack_current(const char* path, uint32_t signature) {
  FILE* f = fopen(path, "rb");
  if (!f)
    return false;
  uint8_t tail[8], want[8] = {'P', 'K', 'S', 'G'};
  put_u32(want + 4, signature);
  const bool same = !fseek(f, -8, SEEK_END) && fread(tail, 1, 8, f) == 8 &&
                    !memcmp(tail, want, 8);
  fclose(f);
  return same;
}

bool picture_pack_build(const char* game_dir,
                        const char* path,
                        uint32_t signature,
                        uint32_t stamp,
                        void (*progress)(int done, int total)) {
  std::vector<std::string> names;
  for (const Entry& e : pictures(game_dir))
    names.push_back(e.path);
  const std::string tmp = std::string(path) + ".tmp";
  FILE* out = fopen(tmp.c_str(), "w+b");
  Inflater* z = new (std::nothrow) Inflater{};
  if (!out || !z || names.empty() || names.size() > 0xFFFF) {
    fprintf(stderr, "[Cardputer] cannot build %s (%u pictures)\n", path,
            unsigned(names.size()));
    if (out)
      fclose(out);
    delete z;
    return false;
  }
  setvbuf(out, nullptr, _IOFBF, 8192);
  // The header and table are written last: a cut-off file is not a pack.
  std::vector<uint8_t> table(16 + names.size() * kEntry, 0);
  fwrite(table.data(), 1, table.size(), out);
  std::vector<uint32_t> name_at;
  for (const std::string& name : names) {
    name_at.push_back(ftell(out));
    fwrite(name.c_str(), 1, name.size() + 1, out);
  }
  uint32_t count = 0;
  Picture p;
  for (size_t i = 0; i < names.size(); ++i) {
    if (progress)
      progress(i, names.size());
    const long back = ftell(out);
    const long px = align(out);
    if (!convert(z, std::string(game_dir) + "/" + names[i], out, &p)) {
      fprintf(stderr, "[Cardputer] not packed: %s\n", names[i].c_str());
      fseek(out, back, SEEK_SET);
      continue;
    }
    const long pal0 = align(out);
    fwrite(p.pal[0], 1, 1024, out);
    long pal1 = pal0;
    if (memcmp(p.pal[0], p.pal[1], 1024)) {
      pal1 = align(out);
      fwrite(p.pal[1], 1, 1024, out);
    }
    uint8_t* e = table.data() + 16 + count++ * kEntry;
    const uint32_t v[8] = {name_at[i],     uint32_t(px),   p.w,      p.h,
                           uint32_t(pal0), uint32_t(pal1), p.bpp[0], p.bpp[1]};
    for (int k = 0; k < 8; ++k)
      put_u32(e + k * 4, v[k]);
  }
  delete z;
  uint8_t tail[8] = {'P', 'K', 'S', 'G'};
  put_u32(tail + 4, signature);
  fwrite(tail, 1, 8, out);
  memcpy(table.data(), "RGSSRB01", 8);
  put_u32(table.data() + 8, count);
  put_u32(table.data() + 12, stamp);
  bool ok = !fseek(out, 0, SEEK_SET) &&
            fwrite(table.data(), 1, table.size(), out) == table.size() &&
            !ferror(out);
  ok = !fclose(out) && ok;
  // FAT's rename does not replace.
  remove(path);
  ok = ok && !rename(tmp.c_str(), path);
  if (!ok)
    fprintf(stderr, "[Cardputer] writing %s failed\n", path);
  return ok;
}

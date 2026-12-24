// trgssx_draw.hxx against the pixels TRGSSX.dll itself answered for the same
// calls (recorded through tools/rgss-dll-host under Wine): each within 4 of
// every channel, as red, green, blue, alpha.
#include "trgssx_draw.hxx"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>

namespace {

struct Canvas {
  int width, height;
  std::vector<int> px;
  Canvas(int w, int h, std::vector<int> pixel = {0, 0, 0, 0})
      : width(w), height(h) {
    for (int i = 0; i < w * h; ++i)
      px.insert(px.end(), pixel.begin(), pixel.end());
  }
  void get(int x, int y, int* c) const {
    std::copy_n(&px[(y * width + x) * 4], 4, c);
  }
  void put(int x, int y, const int* c) {
    std::copy_n(c, 4, &px[(y * width + x) * 4]);
  }
};

// Pixels as "RRGGBBAA", or "count*RRGGBBAA" for a run.
struct Recorded {
  const char* name;
  const char* pixels;
};

const Recorded kRecorded[] = {
    {"op_0",
     "00000000 ffffffff c86432ff 0adc823c c8643280 fa034dc8 2*ffffffff "
     "c86432ff c6f7e2ff e4b299ff fc3a74ff c86432ff ffffffff c86432ff "
     "9c8044ff c86432ff ef1847ff 0adc823c ffffffff c86432ff 0adc8269 "
     "a47b419d ec1050d4 c8643280 ffffffff c86432ff 8091509d c86432bf "
     "f40f49e3 fa034dc8 ffffffff c86432ff b7405cd4 de393ee3 fa034df3"},
    {"op_1",
     "00000000 ffffffff c86432ff 0adc823c c8643280 fa034dc8 6*ffffffff "
     "c86432ff ffffffff ffc864ff ca8850ff e3964bff f3666eff 0adc823c "
     "ffffffff d2ffb4ff 0ff0c969 adf8aa9d f1decad4 c8643280 ffffffff "
     "ffc864ff cb9f639d eca753bf f86675e3 fa034dc8 ffffffff ff677fff "
     "fb4171d4 fc3b69e3 fe058cf3"},
    {"op_2",
     "00000000 2*000000ff 0000003c 00000080 000000c8 ffffffff 000000ff "
     "379bcdff fdcce1ff 9bcde6ff 3bfdc3ff c86432ff 2*000000ff c64d27ff "
     "643219ff 2c620bff 0adc823c 000000ff 007850ff 055f3869 028b5a9d "
     "01da3ad4 c8643280 2*000000ff c53e1f9d 422111bf 186206e3 fa034dc8 "
     "000000ff 32001bff f80338d4 8a0231e3 2d010ef3"},
    {"op_3",
     "00000000 2*000000ff 0000003c 00000080 000000c8 2*ffffffff c86432ff "
     "c6f7e2ff e4b299ff fc3a74ff 2*c86432ff 9c2709ff 9b612dff b2461eff "
     "c51717ff 0adc823c 0adc82ff 075619ff 05cb5e69 086f2d9d 0a0f2dd4 "
     "c8643280 c86432ff 9c2709ff 7f5f299d ab3c17bf c50d14e3 fa034dc8 "
     "fa034dff c4010fff b60343d4 dc022be3 f60121f3"},
    {"op_4",
     "00000000 2*000000ff 0000003c 00000080 000000c8 6*ffffffff c86432ff "
     "ffc864ff ff8b3bff c97837ff e37736ff f3643dff 0adc823c 14ffffff "
     "11ff9bff 0af0a769 0ff8969d 12dda6d4 c8643280 ffc864ff ff8b3bff "
     "ca843b9d ec7e38bf f8643fe3 fa034dc8 ff069aff ff045cff fb0358d4 "
     "fc0355e3 fe035ff3"},
    {"op_ee0086",
     "00000000 ffffffff c86432ff 0adc823c c8643280 fa034dc8 6*ffffffff "
     "c86432ff ffffffff c86432ff c88750ff c86432ff ef666eff 0adc823c "
     "ffffffff cafcb2ff 0adc8269 a6f6a99d ecdecad4 c8643280 ffffffff "
     "c86432ff c89e629d c86432bf f46675e3 fa034dc8 ffffffff fa677fff "
     "fa4171d4 fa3b69e3 fa034df3"},
    {"op_8800c6",
     "00000000 2*000000ff 0000003c 00000080 000000c8 2*ffffffff c86432ff "
     "c6f7e2ff e4b299ff fc3a74ff 3*c86432ff 9b5d27ff c86432ff c8160bff "
     "0adc823c 0adc82ff 084402ff 0adc8269 09611a9d 0a0d08d4 c8643280 "
     "2*c86432ff 7f58209d c86432bf c80c06e3 fa034dc8 fa034dff c80000ff "
     "b70338d4 de0222e3 fa034df3"},
    {"op_660046",
     "00000000 ffffffff c86432ff 0adc823c c8643280 fa034dc8 ffffffff "
     "000000ff 379bcdff fdcce1ff 9bcde6ff 3bfdc3ff c86432ff 379bcdff "
     "000000ff c7774fff 643219ff 53666eff 0adc823c f5237dff c2b8b0ff "
     "055f3869 a0bfa79d e2decad4 c8643280 379bcdff 000000ff c684629d "
     "422111bf 446675e3 fa034dc8 05fcb2ff 32677fff f84171d4 8a3b69e3 "
     "2d010ef3"},
    {"op_440328",
     "00000000 ffffffff c86432ff 0adc823c c8643280 fa034dc8 ffffffff "
     "2*000000ff c3c3c3ff 7f7f7fff 373737ff c86432ff 379bcdff 000000ff "
     "9a7044ff 643219ff 531847ff 0adc823c f5237dff c02030ff 055f3869 "
     "9e43409d e21050d4 c8643280 379bcdff 000000ff 7d774f9d 422111bf "
     "440f49e3 fa034dc8 05fcb2ff 006432ff b4405cd4 6e393ee3 2d010ef3"},
    {"op_330008",
     "00000000 000000ff 379bcdff f5237d3c 379bcd80 05fcb2c8 ffffffff "
     "000000ff 379bcdff fdcce1ff 9bcde6ff 3bfdc3ff c86432ff 000000ff "
     "379bcdff d25543ff 807f7fff 30db96ff 0adc823c 000000ff 379bcdff "
     "90738069 2ea8bf9d 06faafd4 c8643280 000000ff 379bcdff d94c4e9d "
     "678899bf 1de9a2e3 fa034dc8 000000ff 379bcdff f90c5ad4 8d5895e3 "
     "31cfa0f3"},
    {"op_1100a6",
     "00000000 000000ff 379bcdff f5237d3c 379bcd80 05fcb2c8 ffffffff "
     "2*000000ff c3c3c3ff 7f7f7fff 373737ff c86432ff 000000ff 379bcdff "
     "a64e38ff 807f7fff 308c6fff 0adc823c 000000ff 35034dff 90738069 "
     "2d2c579d 062b35d4 c8643280 000000ff 379bcdff 903f3c9d 678899bf "
     "1d9176e3 fa034dc8 000000ff 059880ff b50b45d4 705769e3 31cfa0f3"},
    {"skew_-30",
     "14*00000000 1e0000ff 5a0000ff 960000ff 5a00007f 8*00000000 003c00ff "
     "3c3c00ff 783c00ff b43c00ff 9*00000000 1e7800ff 5a7800ff 967800ff "
     "5a3c007f 8*00000000 00b400ff 3cb400ff 78b400ff b4b400ff 17*00000000"},
    {"skew_60",
     "18*00000000 1e0000ff 5a0000ff 960000ff 5a00007f 6*00000000 003c00ff "
     "3c3c00ff 783c00ff b43c00ff 7*00000000 1e7800ff 5a7800ff 967800ff "
     "5a3c007f 6*00000000 00b400ff 3cb400ff 78b400ff b4b400ff 19*00000000"},
    {"fit",
     "16*00000000 612d2d96 6735359a 5c252592 5117178b 45080883 9*00000000 "
     "4b0f0f87 835959ac 997777bb 8e6868b4 835959ac 784a4aa5 6c3b3b9d "
     "612d2d96 561e1e8e 4b0f0f87 5*00000000 6c3b3b9d a48787c3 ccbabadd "
     "c0ababd5 b59d9dce a98d8dc6 9f7f7fbf 724444a1 45080883 5*00000000 "
     "561e1e8e 8e6868b4 c6b3b3d9 ffffffff d2c2c2e1 a48787c3 784a4aa5 "
     "4b0f0f87 6*00000000 40000080 784a4aa5 af9595ca d7c9c9e4 a98d8dc6 "
     "7e5252a9 5117178b 8*00000000 612d2d96 997777bb af9595ca 835959ac "
     "561e1e8e 9*00000000 4b0f0f87 835959ac 896161b0 5c252592 11*00000000 "
     "6c3b3b9d 612d2d96 12*00000000 561e1e8e 36*00000000"},
    {"star",
     "7*00000000 272727ff 13*00000000 4e4e4eff 12*00000000 0c0c0cff "
     "757575ff 0a0a0aff 11*00000000 3a3a3aff 9c9c9cff 313131ff 7*00000000 "
     "1e1e1eff 646464ff 2*808080ff 3*00000000 808080ff 787878ff 2c2c2cff "
     "6*00000000 3c3c3cff 5*00000000 0b0b0bff 12*00000000 3a3a3aff "
     "9*00000000 757575ff 626262ff 00000000 787878ff 616161ff 8*00000000 "
     "232323ff 414141ff 2*00000000 0a0a0aff 505050ff 1d1d1dff 7*00000000 "
     "212121ff 5*00000000 282828ff 31*00000000"},
    {"round",
     "16*00000000 464646ff 595959ff 6a6a6aff 777777ff 7e7e7eff 9*00000000 "
     "575757ff 707070ff 848484ff 969696ff 9d9d9dff 9b9b9bff 909090ff "
     "7d7d7dff 636363ff 464646ff 5*00000000 828282ff 9b9b9bff afafafff "
     "2*bcbcbcff acacacff 949494ff 777777ff 5a5a5aff 5*00000000 8e8e8eff "
     "acacacff c5c5c5ff dbdbdbff dcdcdcff c4c4c4ff a6a6a6ff 838383ff "
     "6*00000000 949494ff b2b2b2ff cfcfcfff edededff f2f2f2ff cfcfcfff "
     "adadadff 8*00000000 acacacff c5c5c5ff dbdbdbff dcdcdcff c4c4c4ff "
     "9*00000000 9b9b9bff afafafff 2*bcbcbcff 11*00000000 969696ff 9d9d9dff "
     "12*00000000 777777ff 36*00000000"},
    {"regular",
     "20*00000000 282828ff 323232ff 11*00000000 414141ff 5a5a5aff 646464ff "
     "5d5d5dff 9*00000000 404040ff 686868ff 868686ff 979797ff 919191ff "
     "747474ff 7*00000000 262626ff 555555ff 838383ff acacacff c9c9c9ff "
     "bfbfbfff 969696ff 636363ff 5*00000000 000000ff 2f2f2fff 5f5f5fff "
     "8e8e8eff bdbdbdff edededff ddddddff a6a6a6ff 6f6f6fff 373737ff "
     "5*00000000 262626ff 555555ff 838383ff acacacff c9c9c9ff bfbfbfff "
     "969696ff 636363ff 7*00000000 404040ff 686868ff 868686ff 979797ff "
     "919191ff 747474ff 9*00000000 414141ff 5a5a5aff 646464ff 5d5d5dff "
     "11*00000000 282828ff 323232ff 34*00000000"},
    {"line",
     "0adc823c 3*694f369d 11*0adc823c 694f369d 2*0adc823c 6*694f369d "
     "6*0adc823c 694f369d 7*0adc823c 3*694f369d 3*0adc823c 694f369d "
     "8*0adc823c 694f369d 5*0adc823c 694f369d 6*0adc823c 694f369d "
     "6*0adc823c 694f369d 5*0adc823c 694f369d 7*0adc823c 694f369d "
     "5*0adc823c 694f369d 8*0adc823c 694f369d 3*0adc823c 694f369d "
     "9*0adc823c 694f369d 2*0adc823c 694f369d 11*0adc823c 2*694f369d "
     "12*0adc823c 694f369d 22*0adc823c"},
    {"thick",
     "15*00000000 10*ffffffff 4*00000000 10*ffffffff 4*00000000 2*ffffffff "
     "6*00000000 2*ffffffff 4*00000000 2*ffffffff 6*00000000 2*ffffffff "
     "4*00000000 2*ffffffff 6*00000000 2*ffffffff 4*00000000 2*ffffffff "
     "6*00000000 2*ffffffff 4*00000000 2*ffffffff 6*00000000 2*ffffffff "
     "4*00000000 10*ffffffff 4*00000000 10*ffffffff 31*00000000"},
    {"spoke",
     "7*00000000 ffffffff 13*00000000 ffffffff 10*00000000 ffffffff "
     "2*00000000 ffffffff 2*00000000 ffffffff 8*00000000 ffffffff 00000000 "
     "ffffffff 00000000 ffffffff 10*00000000 3*ffffffff 7*00000000 "
     "11*ffffffff 7*00000000 3*ffffffff 10*00000000 ffffffff 00000000 "
     "ffffffff 00000000 ffffffff 8*00000000 ffffffff 2*00000000 ffffffff "
     "2*00000000 ffffffff 10*00000000 ffffffff 13*00000000 ffffffff "
     "20*00000000"},
};

std::vector<int> expand(const char* text) {
  std::vector<int> out;
  while (*text) {
    long count = 1;
    const char* star = std::strpbrk(text, "* ");
    if (star && *star == '*') {
      count = std::strtol(text, nullptr, 10);
      text = star + 1;
    }
    const unsigned long pixel = std::strtoul(text, nullptr, 16);
    for (; count > 0; --count)
      for (int shift = 24; shift >= 0; shift -= 8)
        out.push_back(static_cast<int>(pixel >> shift & 255));
    text += 8;
    text += *text == ' ';
  }
  return out;
}

std::map<std::string, Canvas> draw() {
  using trgssx::Point;
  std::map<std::string, Canvas> all;
  const int colors[6][4] = {{0, 0, 0, 0},        {255, 255, 255, 255},
                            {200, 100, 50, 255}, {10, 220, 130, 60},
                            {200, 100, 50, 128}, {250, 3, 77, 200}};
  Canvas rows(6, 6), columns(6, 6), shades(4, 4);
  for (int y = 0; y < 6; ++y)
    for (int x = 0; x < 6; ++x) {
      rows.put(x, y, colors[y]);
      columns.put(x, y, colors[x]);
      const int shade[4] = {x * 60, y * 60, 0, 255};
      if (x < 4 && y < 4)
        shades.put(x, y, shade);
    }
  for (int op : {0, 1, 2, 3, 4, 0xEE0086, 0x8800C6, 0x660046, 0x440328,
                 0x330008, 0x1100A6}) {
    char name[16];
    std::snprintf(name, sizeof name, "op_%x", static_cast<unsigned>(op));
    Canvas c = rows;
    trgssx::copy(c, 0, 0, 6, 6, columns, 0, 0, op, nullptr, 0);
    all.emplace(name, c);
  }
  for (int slope : {-30, 60}) {
    Canvas c(12, 6);
    trgssx::skew(c, 1, 1, shades, 0, 0, 4, 4, slope, 255, false);
    all.emplace("skew_" + std::to_string(slope), c);
  }
  const std::vector<Point> triangle = {{1, 1}, {12, 3}, {5, 11}};
  const std::vector<Point> star = {{7, 0}, {11, 11}, {0, 4}, {13, 4}, {3, 11}};
  const std::vector<Point> diamond = {{7, 1}, {12, 6}, {7, 11}, {2, 6}};
  const auto fill = [&](const char* name, const std::vector<Point>& points,
                        uint32_t outer, bool round,
                        const trgssx::Circle* circle) {
    Canvas c(14, 12);
    trgssx::fill(c, points, 0xFFFFFFFF, outer, round, false, circle);
    all.emplace(name, c);
  };
  const trgssx::Circle circle = {{7, 6}, 5};
  fill("fit", triangle, 0x80800000, false, nullptr);
  fill("star", star, 0xFF000000, false, nullptr);
  fill("round", triangle, 0xFF000000, true, nullptr);
  fill("regular", diamond, 0xFF000000, true, &circle);
  Canvas line(14, 12, {10, 220, 130, 60}), thick(14, 12), spoke(14, 12);
  trgssx::stroke(line, triangle, 0x80C86432, 1, false, false);
  trgssx::stroke(thick, {{2, 2}, {10, 2}, {10, 9}, {2, 9}}, 0xFFFFFFFF, 2,
                 false, false);
  trgssx::stroke(spoke,
                 {{7, 6},
                  {7, 1},
                  {10, 3},
                  {12, 6},
                  {10, 9},
                  {7, 11},
                  {4, 9},
                  {2, 6},
                  {4, 3}},
                 0xFFFFFFFF, 1, true, false);
  all.emplace("line", line);
  all.emplace("thick", thick);
  all.emplace("spoke", spoke);
  return all;
}

// Shapes the DLL cannot be asked about under Wine, or must not be: far off the
// canvas, with nothing in them, and with smooth edges.
int odd_ones() {
  int failures = 0;
  Canvas c(8, 8);
  const std::vector<int> blank = c.px;
  trgssx::fill(c, {{1, 1}, {5, 5}}, ~0u, ~0u, false, false);
  trgssx::fill(c, {{2, 2}, {2, 2}, {2, 2}}, ~0u, ~0u, true, true);
  trgssx::stroke(c, {{1, 1}, {5, 5}}, ~0u, 1, false, false);
  trgssx::stroke(c, {{-2000000000, -9}, {2000000000, -9}, {-9, -2000000000}},
                 ~0u, 1, false, false);
  trgssx::copy(c, 9, 0, 4, 4, c, 0, 0, 0, nullptr, 0);
  trgssx::copy(c, 0, 0, 4, 4, c, 0, -2000000000, 0, nullptr, 0);
  trgssx::skew(c, -90, -90, c, -5, -5, 8, 8, 89, 255, false);
  trgssx::skew(c, 0, 0, c, 0, 0, 8, 0, 10, 255, false);
  if (c.px != blank) {
    std::puts("FAIL something was drawn from nothing or from off the canvas");
    ++failures;
  }
  trgssx::fill(c, {{1, 1}, {7, 1}, {1, 7}}, ~0u, ~0u, false, true);
  int edge[4], middle[4];
  c.get(4, 3, edge);
  c.get(2, 2, middle);
  if (middle[3] != 255 || edge[3] < 64 || edge[3] > 192) {
    std::printf("FAIL smooth edges: %d inside, %d on the edge\n", middle[3],
                edge[3]);
    ++failures;
  }
  return failures;
}

}  // namespace

int main() {
  const std::map<std::string, Canvas> all = draw();
  int failures = odd_ones();
  for (const Recorded& want : kRecorded) {
    const std::vector<int> pixels = expand(want.pixels);
    const Canvas& got = all.at(want.name);
    int off = 0, most = 0;
    for (size_t i = 0; i < pixels.size() && i < got.px.size(); ++i) {
      const int by = std::abs(pixels[i] - got.px[i]);
      off += by > 4;
      most = std::max(most, by);
    }
    if (off || pixels.size() != got.px.size()) {
      std::printf("FAIL %s: %d channels off, by up to %d\n", want.name, off,
                  most);
      ++failures;
    }
  }
  if (!failures)
    std::printf("ok: %zu drawings match TRGSSX.dll's\n",
                sizeof kRecorded / sizeof *kRecorded);
  return failures != 0;
}

// A 5x7 pixel font for the few labels drawn outside the game picture (the SDL
// window's frame-rate label, the Android pad's buttons): digits and the
// handful of letters and marks they use.
#pragma once

#include <algorithm>

namespace tiny_font {

// Rows of a glyph, top first, '#' set. Null for a character it lacks.
inline const char* const* glyph(char c) {
  struct G {
    char c;
    const char* rows[7];
  };
  static const G kGlyphs[] = {
      {'0', {".###.", "#...#", "#..##", "#.#.#", "##..#", "#...#", ".###."}},
      {'1', {"..#..", ".##..", "..#..", "..#..", "..#..", "..#..", ".###."}},
      {'2', {".###.", "#...#", "....#", "...#.", "..#..", ".#...", "#####"}},
      {'3', {"####.", "....#", "....#", ".###.", "....#", "....#", "####."}},
      {'4', {"...#.", "..##.", ".#.#.", "#..#.", "#####", "...#.", "...#."}},
      {'5', {"#####", "#....", "####.", "....#", "....#", "#...#", ".###."}},
      {'6', {"..##.", ".#...", "#....", "####.", "#...#", "#...#", ".###."}},
      {'7', {"#####", "....#", "...#.", "..#..", ".#...", ".#...", ".#..."}},
      {'8', {".###.", "#...#", "#...#", ".###.", "#...#", "#...#", ".###."}},
      {'9', {".###.", "#...#", "#...#", ".####", "....#", "...#.", ".##.."}},
      {'B', {"####.", "#...#", "#...#", "####.", "#...#", "#...#", "####."}},
      {'C', {".###.", "#...#", "#....", "#....", "#....", "#...#", ".###."}},
      {'F', {"#####", "#....", "#....", "####.", "#....", "#....", "#...."}},
      {'P', {"####.", "#...#", "#...#", "####.", "#....", "#....", "#...."}},
      {'S', {".####", "#....", "#....", ".###.", "....#", "....#", "####."}},
      {'U', {"#...#", "#...#", "#...#", "#...#", "#...#", "#...#", ".###."}},
      {'m', {".....", ".....", "##.#.", "#.#.#", "#.#.#", "#.#.#", "#.#.#"}},
      {'s', {".....", ".....", ".####", "#....", ".###.", "....#", "####."}},
      {'%', {"##...", "##..#", "...#.", "..#..", ".#...", "#..##", "...##"}},
      {',', {".....", ".....", ".....", ".....", ".##..", "..#..", ".#..."}},
      {'|', {"..#..", "..#..", "..#..", "..#..", "..#..", "..#..", "..#.."}},
      {'(', {"...#.", "..#..", ".#...", ".#...", ".#...", "..#..", "...#."}},
      {')', {".#...", "..#..", "...#.", "...#.", "...#.", "..#..", ".#..."}},
  };
  for (const G& g : kGlyphs)
    if (g.c == c)
      return g.rows;
  return nullptr;
}

// A cell is six pixels wide (a column of space) and nine tall.
constexpr int kCellW = 6;
constexpr int kCellH = 9;

// Calls `fill(x, y, w, h)` for each lit pixel of `text` (newlines start a
// row) with its top-left at (x, y), each font pixel `px` units square.
template <typename Fill>
void draw(const char* text, float x, float y, float px, Fill fill) {
  float cx = x;
  for (const char* p = text; *p; ++p) {
    if (*p == '\n') {
      cx = x;
      y += kCellH * px;
      continue;
    }
    if (const char* const* rows = glyph(*p))
      for (int gy = 0; gy < 7; ++gy)
        for (int gx = 0; gx < 5; ++gx)
          if (rows[gy][gx] == '#')
            fill(cx + gx * px, y + gy * px, px, px);
    cx += kCellW * px;
  }
}

// The size `text` takes at `px`.
inline void measure(const char* text, float px, float& w, float& h) {
  int cols = 0, widest = 0, rows = 1;
  for (const char* p = text; *p; ++p) {
    if (*p == '\n') {
      ++rows;
      cols = 0;
      continue;
    }
    widest = std::max(widest, ++cols);
  }
  w = widest * kCellW * px;
  h = rows * kCellH * px;
}

}  // namespace tiny_font

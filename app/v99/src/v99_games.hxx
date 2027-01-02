// The V99 game list: /v99/games.txt on the card names the game folders under
// /rpg2k, one per line. The loader writes the picked name to /v99/game.txt and
// the engine plays that folder. Plain text only, so host tests can build it.
#pragma once

#include <cstddef>
#include <cstring>

constexpr int kMaxGames = 8;
constexpr size_t kGameName = 32;  // longest name kept, with its NUL

struct GameName {
  char text[kGameName];
};

// Fills `out` from `text` (n bytes) and returns how many names it found. Blank
// lines and lines starting with '#' are skipped, surrounding blanks and CR are
// trimmed, and a name with a '/' or "." / ".." is refused so it cannot leave
// /rpg2k. Names past kMaxGames or kGameName - 1 characters are dropped.
inline int parse_games(const char* text, size_t n, GameName (&out)[kMaxGames]) {
  int count = 0;
  size_t line = 0;
  while (line < n && count < kMaxGames) {
    size_t end = line;
    while (end < n && text[end] != '\n')
      ++end;
    size_t first = line, last = end;
    while (first < last &&
           (text[first] == ' ' || text[first] == '\t' || text[first] == '\r'))
      ++first;
    while (last > first && (text[last - 1] == ' ' || text[last - 1] == '\t' ||
                            text[last - 1] == '\r'))
      --last;
    const size_t len = last - first;
    const bool dots =
        (len == 1 && text[first] == '.') ||
        (len == 2 && text[first] == '.' && text[first + 1] == '.');
    if (len && text[first] != '#' && len < kGameName && !dots &&
        !std::memchr(text + first, '/', len)) {
      std::memcpy(out[count].text, text + first, len);
      out[count].text[len] = 0;
      ++count;
    }
    line = end + 1;
  }
  return count;
}

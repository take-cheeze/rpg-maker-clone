// DynRPG's parsed event comments, shared by dynrpg-host and dynrpg-emu.
#pragma once
#include <cctype>
#include <cstdlib>
#include <cstring>
#include <string>

enum { PARAM_NUMBER, PARAM_STRING, PARAM_TOKEN };
struct Parameter {
  int type;
  alignas(8) double number;  // as MinGW lays it out
  char text[200];
};
struct Comment {
  char command[200];
  int count;
  Parameter parameters[100];
};
static_assert(sizeof(Parameter) == 216 && sizeof(Comment) == 21808,
              "layout differs from the SDK's");

// FreeBASIC's Val(): the leading decimal number, 0 if there is none.
inline double val(const char* s) {
  const char* digits = s + (*s == '-');
  if (!isdigit((unsigned char)*digits) && *digits != '.')
    return 0;
  if (*digits == '0' && (digits[1] == 'x' || digits[1] == 'X'))
    return 0;
  return strtod(s, nullptr);
}

// DynRPG 0.20's ParseComment (loader/dynloader.bas): bytewise, ASCII-only
// lowercasing, spaces and line breaks ignored outside the command.
template <class Variable, class HeroName>
void parse_comment(const char* text,
                   Comment& out,
                   Variable variable,
                   HeroName actor_name) {
  memset(&out, 0, sizeof(out));
  if (*text != '@')
    return;
  auto lower = [](char c) { return c >= 'A' && c <= 'Z' ? char(c + 32) : c; };
  auto blank = [](char c) { return c == ' ' || c == '\r' || c == '\n'; };
  const char* p = text + 1;
  for (unsigned n = 0; *p && *p != ' '; ++p)
    if (n + 1 < sizeof(out.command))
      out.command[n++] = lower(*p);
  if (!*p)
    return;
  int derefs = 0;
  bool hero = false;
  while (out.count < 100 && *++p) {
    if (blank(*p))
      continue;
    if (*p == 'v' || *p == 'V') {
      ++derefs;
      continue;
    }
    if ((*p == 'n' || *p == 'N') && !derefs && !hero) {
      hero = true;
      continue;
    }
    Parameter& param = out.parameters[out.count++];
    const size_t room = sizeof(param.text) - 1;
    size_t n = 0;
    if (isdigit((unsigned char)*p) || *p == '.' || *p == '-') {
      std::string digits;
      for (; *p && *p != ','; ++p)
        if (!blank(*p))
          digits.push_back(*p);
      double number = val(digits.c_str());
      for (; derefs; --derefs)
        number = variable(static_cast<int>(number));
      if (hero) {
        param.type = PARAM_STRING;
        const std::string name = actor_name(static_cast<int>(number));
        strncpy(param.text, name.c_str(), room);
      } else {
        param.type = PARAM_NUMBER;
        param.number = number;
      }
      hero = false;
    } else if (*p == '"') {
      param.type = PARAM_STRING;
      for (++p; *p; ++p) {
        if (*p == '\r' || *p == '\n')
          continue;
        if (*p == '"' && p[1] != '"') {
          while (*p && *p != ',')
            ++p;
          break;
        }
        if (*p == '"')
          ++p;
        if (n < room)
          param.text[n++] = *p;
      }
      derefs = 0;
      hero = false;
    } else {
      param.type = PARAM_TOKEN;
      if (hero)
        param.text[n++] = 'n';
      for (int i = 0; i < derefs && n < room; ++i)
        param.text[n++] = 'v';
      for (; *p && *p != ','; ++p)
        if (!blank(*p) && n < room)
          param.text[n++] = lower(*p);
      derefs = 0;
      hero = false;
    }
    if (!*p)
      break;
  }
}

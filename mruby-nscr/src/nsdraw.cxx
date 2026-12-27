// The pictures of NSLua's direct drawing (NSD..) functions: numbered buffers of
// R, G, B, A bytes, top row first. mrblib/draw.rb says which is which.
#include <mruby.h>
#include <mruby/array.h>
#include <mruby/string.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <map>
#include <string>
#include <vector>

namespace {

struct Picture {
  int w = 0;
  int h = 0;
  std::vector<uint8_t> px;
};
std::map<mrb_int, Picture> pictures;

enum Mode { COPY, BLEND, ADD };

Picture* find(mrb_int no) {
  const auto it = pictures.find(no);
  return it == pictures.end() ? nullptr : &it->second;
}

double number(mrb_state* M, mrb_value list, mrb_int i) {
  const mrb_value v = mrb_ary_ref(M, list, i);
  return mrb_float_p(v) ? double(mrb_float(v)) : double(mrb_integer(v));
}

// The part [from, to) of a span at `at` that lies in 0...size, in 64 bits: a
// script's numbers may be anything.
void clip(int64_t at, int64_t size, int64_t& from, int64_t& to) {
  from = std::max(from, -at);
  to = std::min(to, size - at);
}

// Every target is an opaque screen, so its alpha stays 255.
void mix(uint8_t* d, const uint8_t* s, int mode, int alpha) {
  if (mode == COPY) {
    std::memcpy(d, s, 3);
    d[3] = 255;
    return;
  }
  const int a = s[3] * alpha / 255;
  for (int c = 0; c < 3; ++c)
    d[c] = uint8_t(mode == ADD ? std::min(255, d[c] + s[c] * a / 255)
                               : d[c] + (s[c] - d[c]) * a / 255);
}

// _put(no, w, h, bytes): false if the size does not fit.
mrb_value put(mrb_state* M, mrb_value) {
  mrb_int no, w, h, size;
  const char* bytes;
  mrb_get_args(M, "iiis", &no, &w, &h, &bytes, &size);
  if (w < 1 || h < 1 || int64_t(w) * h * 4 != size)
    return mrb_false_value();
  Picture& p = pictures[no];
  p.w = int(w);
  p.h = int(h);
  p.px.assign(bytes, bytes + size);
  return mrb_true_value();
}

mrb_value rgba(mrb_state* M, mrb_value) {
  mrb_int no;
  mrb_get_args(M, "i", &no);
  const Picture* p = find(no);
  if (!p)
    return mrb_nil_value();
  return mrb_str_new(M, reinterpret_cast<const char*>(p->px.data()),
                     p->px.size());
}

mrb_value size(mrb_state* M, mrb_value) {
  mrb_int no;
  mrb_get_args(M, "i", &no);
  const Picture* p = find(no);
  if (!p)
    return mrb_nil_value();
  const mrb_value out = mrb_ary_new(M);
  mrb_ary_push(M, out, mrb_fixnum_value(p->w));
  mrb_ary_push(M, out, mrb_fixnum_value(p->h));
  return out;
}

mrb_value drop(mrb_state* M, mrb_value) {
  mrb_int no;
  mrb_get_args(M, "i", &no);
  pictures.erase(no);
  return mrb_nil_value();
}

// _fill(no, [left, top, right, bottom, r, g, b])
mrb_value fill(mrb_state* M, mrb_value) {
  mrb_int no;
  mrb_value v;
  mrb_get_args(M, "iA", &no, &v);
  Picture* p = find(no);
  if (!p)
    return mrb_false_value();
  int64_t x0 = int64_t(number(M, v, 0)), y0 = int64_t(number(M, v, 1));
  int64_t x1 = int64_t(number(M, v, 2)), y1 = int64_t(number(M, v, 3));
  uint8_t colour[4] = {0, 0, 0, 255};
  for (int c = 0; c < 3; ++c)
    colour[c] = uint8_t(std::clamp(number(M, v, 4 + c), 0.0, 255.0));
  clip(0, p->w, x0, x1);
  clip(0, p->h, y0, y1);
  for (int64_t y = y0; y < y1; ++y)
    for (int64_t x = x0; x < x1; ++x)
      std::memcpy(&p->px[(y * p->w + x) * 4], colour, 4);
  return mrb_true_value();
}

// _blit(to, from, [x, y, w, h, source x, source y], mode, alpha)
mrb_value blit(mrb_state* M, mrb_value) {
  mrb_int to, from, mode, alpha;
  mrb_value v;
  mrb_get_args(M, "iiAii", &to, &from, &v, &mode, &alpha);
  Picture* d = find(to);
  const Picture* s = find(from);
  if (!d || !s)
    return mrb_false_value();
  int64_t n[6];
  for (int i = 0; i < 6; ++i)
    n[i] = int64_t(number(M, v, i));
  int64_t x0 = 0, x1 = n[2], y0 = 0, y1 = n[3];
  clip(n[0], d->w, x0, x1);
  clip(n[4], s->w, x0, x1);
  clip(n[1], d->h, y0, y1);
  clip(n[5], s->h, y0, y1);
  const int a = int(std::clamp<mrb_int>(alpha, 0, 255));
  for (int64_t y = y0; y < y1; ++y) {
    if (x0 >= x1)
      break;
    uint8_t* dp = &d->px[((n[1] + y) * d->w + n[0] + x0) * 4];
    const uint8_t* sp = &s->px[((n[5] + y) * s->w + n[4] + x0) * 4];
    for (int64_t x = x0; x < x1; ++x, dp += 4, sp += 4)
      mix(dp, sp, int(mode), a);
  }
  return mrb_true_value();
}

// _turn(to, from, [centre x, centre y, source x, source y, w, h, scale x,
// scale y, degrees], mode, alpha): counterclockwise, as lsp2 turns.
mrb_value turn(mrb_state* M, mrb_value) {
  mrb_int to, from, mode, alpha;
  mrb_value v;
  mrb_get_args(M, "iiAii", &to, &from, &v, &mode, &alpha);
  Picture* d = find(to);
  const Picture* s = find(from);
  if (!d || !s)
    return mrb_false_value();
  double n[9];
  for (int i = 0; i < 9; ++i) {
    n[i] = number(M, v, i);
    if (!std::isfinite(n[i]))
      return mrb_true_value();
  }
  const double w = n[4], h = n[5], sx = n[6], sy = n[7];
  if (w <= 0 || h <= 0 || sx == 0 || sy == 0)
    return mrb_true_value();
  const double turned = n[8] * 3.14159265358979323846 / 180;
  const double co = std::cos(turned), si = std::sin(turned);
  const double reach = std::hypot(w * sx, h * sy) / 2 + 2;
  const auto edge = [](double at, int size) {
    return int(std::clamp(at, 0.0, double(size)));
  };
  const int left = edge(n[0] - reach, d->w), right = edge(n[0] + reach, d->w);
  const int top = edge(n[1] - reach, d->h), bottom = edge(n[1] + reach, d->h);
  const int a = int(std::clamp<mrb_int>(alpha, 0, 255));
  // whole pixels, so an odd size unturned is the same as _blit's
  const double middle_x = std::floor(w / 2), middle_y = std::floor(h / 2);
  for (int y = top; y < bottom; ++y)
    for (int x = left; x < right; ++x) {
      const double dx = x + 0.5 - n[0], dy = y + 0.5 - n[1];
      const double u = std::floor((dx * co - dy * si) / sx + middle_x);
      const double t = std::floor((dx * si + dy * co) / sy + middle_y);
      if (u < 0 || t < 0 || u >= w || t >= h)
        continue;
      const double px = u + n[2], py = t + n[3];
      if (px < 0 || py < 0 || px >= s->w || py >= s->h)
        continue;
      mix(&d->px[(size_t(y) * d->w + x) * 4],
          &s->px[(size_t(py) * s->w + size_t(px)) * 4], int(mode), a);
    }
  return mrb_true_value();
}

// _swap(bytes): red and blue change places, for a DLL's B, G, R, A.
mrb_value swap(mrb_state* M, mrb_value) {
  const char* bytes;
  mrb_int size;
  mrb_get_args(M, "s", &bytes, &size);
  std::string out(bytes, size);
  for (size_t i = 0; i + 3 < out.size(); i += 4)
    std::swap(out[i], out[i + 2]);
  return mrb_str_new(M, out.data(), out.size());
}

}  // namespace

void nscr_init_draw(mrb_state* M) {
  RClass* module = mrb_define_module(M, "NSDraw");
  mrb_define_module_function(M, module, "_put", put, MRB_ARGS_REQ(4));
  mrb_define_module_function(M, module, "_rgba", rgba, MRB_ARGS_REQ(1));
  mrb_define_module_function(M, module, "_size", size, MRB_ARGS_REQ(1));
  mrb_define_module_function(M, module, "_drop", drop, MRB_ARGS_REQ(1));
  mrb_define_module_function(M, module, "_fill", fill, MRB_ARGS_REQ(2));
  mrb_define_module_function(M, module, "_blit", blit, MRB_ARGS_REQ(5));
  mrb_define_module_function(M, module, "_turn", turn, MRB_ARGS_REQ(5));
  mrb_define_module_function(M, module, "_swap", swap, MRB_ARGS_REQ(1));
}

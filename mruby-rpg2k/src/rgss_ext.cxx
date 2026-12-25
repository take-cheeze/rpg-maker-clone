#include <math.h>  // ::round: the Maix toolchain's <cmath> has no std::round
#include <mruby.h>
#include <mruby/class.h>
#include <mruby/string.h>

#include <cmath>
#include <cstdint>
#include <cstdio>

#include "exp_curve.hxx"

namespace {

// INT32_ARITH: engine arithmetic whose intermediate leaves 32 bits on real
// data, done in int64_t, so a 32-bit mrb_int build needs no bignum.
mrb_value saturated(mrb_state* M, int64_t v) {
  if (v > INT32_MAX)
    v = INT32_MAX;
  if (v < INT32_MIN)
    v = INT32_MIN;
  return mrb_int_value(M, static_cast<mrb_int>(v));
}

// Game.var_op(op, cur, val): Control Variables' operation (0 =, 1 +, 2 -, 3 *,
// 4 /, 5 %, 6 |, 7 &, 8 ^, 9 <<, 10 >>; any other op keeps cur), saturated to
// 32 bits. / and % truncate toward zero as RPG_RT's C++ does (mruby's floor); a
// zero divisor leaves / unchanged and makes % zero, as the reference
// implementation does. The caller clamps to the variable range, inside 32 bits,
// so the stored value is the clamp of the exact result. Operands past 32 bits
// (a 64-bit mrb_int only) are saturated first.
mrb_value var_op(mrb_state* M, mrb_value) {
  mrb_int op, cur, val;
  if (mrb_get_argc(M) == 3 && mrb_fixnum_p(mrb_get_argv(M)[0]) &&
      mrb_fixnum_p(mrb_get_argv(M)[1]) && mrb_fixnum_p(mrb_get_argv(M)[2])) {
    const mrb_value* a = mrb_get_argv(M);
    op = mrb_fixnum(a[0]);
    cur = mrb_fixnum(a[1]);
    val = mrb_fixnum(a[2]);
  } else {
    mrb_get_args(M, "iii", &op, &cur, &val);
  }
  const int64_t a = cur < INT32_MIN   ? INT32_MIN
                    : cur > INT32_MAX ? INT32_MAX
                                      : cur;
  const int64_t b = val < INT32_MIN   ? INT32_MIN
                    : val > INT32_MAX ? INT32_MAX
                                      : val;
  switch (op) {
    case 0:
      return saturated(M, b);
    case 1:
      return saturated(M, a + b);
    case 2:
      return saturated(M, a - b);
    case 3:
      return saturated(M, a * b);
    case 4:
      return saturated(M, b == 0 ? a : a / b);
    case 5:
      return saturated(M, b == 0 ? 0 : a % b);
    case 6:  // to 10: the Maniac Patch's | & ^ << >>
      return saturated(M, a | b);
    case 7:
      return saturated(M, a & b);
    case 8:
      return saturated(M, a ^ b);
    case 9:
      return saturated(
          M, static_cast<int32_t>(static_cast<uint32_t>(a) << (b & 31)));
    case 10:
      return saturated(
          M, static_cast<int32_t>(static_cast<uint32_t>(a) >> (b & 31)));
    default:
      return saturated(M, a);
  }
}

// Game.mul_div(a, b, c): (a * b) / c floored, as Integer#/ does, the product
// in 64 bits. A product or result past 32 bits raises RangeError.
mrb_value mul_div(mrb_state* M, mrb_value) {
  mrb_int a, b, c;
  mrb_get_args(M, "iii", &a, &b, &c);
  if (c == 0) {
    mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(ZeroDivisionError)),
              "divided by 0");
  }
  int64_t p;
  if (a < INT32_MIN || a > INT32_MAX || b < INT32_MIN || b > INT32_MAX ||
      __builtin_mul_overflow(static_cast<int64_t>(a), static_cast<int64_t>(b),
                             &p)) {
    mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(RangeError)),
              "integer overflow in mul_div");
  }
  int64_t q = p / c;
  if (p % c != 0 && (p < 0) != (c < 0))
    --q;
  if (q > INT32_MAX || q < INT32_MIN) {
    mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(RangeError)),
              "integer overflow in mul_div");
  }
  return mrb_int_value(M, static_cast<mrb_int>(q));
}

// Game.exp_curve(basic, increase, correction, n, cap): Actor#calc_exp's RPG2000
// curve (see exp_curve.hxx) in C locals, so no step boxes a Float. Integers in
// and out: a no-Float build (MRB_NO_FLOAT) runs it too, on double, which is
// mrb_float elsewhere.
mrb_value exp_curve(mrb_state* M, mrb_value) {
  mrb_int basic, increase, correction, n, cap;
  mrb_get_args(M, "iiiii", &basic, &increase, &correction, &n, &cap);
  const rpg2k::ExpCurveResult r =
      rpg2k::exp_curve_loop<double>(basic, increase, correction, n, cap);
  if (r.status == rpg2k::ExpCurveStatus::overflow || r.value < MRB_INT_MIN) {
    mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(RangeError)),
              "integer overflow in exp_curve");
  }
  return mrb_int_value(M, static_cast<mrb_int>(r.value));
}

// Game.maniac_math(function, a, b, c, d): the Maniac Patch's functions, by
// their numbers in its expressions, on double or 64 bits, truncated and
// saturated to 32 bits.
mrb_value maniac_math(mrb_state* M, mrb_value) {
  mrb_int function, ia, ib, ic, id;
  mrb_get_args(M, "iiiii", &function, &ia, &ib, &ic, &id);
  const int64_t a = ia, b = ib, c = ic, d = id;
  const double degree = 3.14159265358979323846 / 180;
  double v = 0;
  switch (function) {
    case 7:
      v = std::pow(double(a), double(b));
      break;
    case 8:
      v = std::sqrt(std::fabs(double(a))) * double(a < 0 ? -b : b);
      break;
    case 9:
      v = std::sin(double(a) / double(b ? b : 1) * degree) * double(c);
      break;
    case 10:
      v = std::cos(double(a) / double(b ? b : 1) * degree) * double(c);
      break;
    case 11:
      v = std::atan2(double(a), double(b)) / degree * double(c);
      break;
    case 16:
      return saturated(M, a * b / (c ? c : 1));
    case 17:
      v = double(a) / double(b ? b : 1) * double(c);
      break;
    case 19:
      v = d ? double(a) + double(b - a) * double(c) / double(d) : double(a);
      break;
  }
  if (v != v)
    v = 0;
  // sin 30 is a hair under 0.5: what is a whole number but for that counts as
  // it
  const double near = ::round(v);
  if (std::fabs(v - near) < 1e-6)
    v = near;
  if (v >= INT32_MAX)
    return mrb_int_value(M, INT32_MAX);
  if (v <= INT32_MIN)
    return mrb_int_value(M, INT32_MIN);
  return mrb_int_value(M, static_cast<mrb_int>(v));
}

// Game.maniac_hex(n): the hexadecimal digits of its 32 bits.
mrb_value maniac_hex(mrb_state* M, mrb_value) {
  mrb_int n;
  mrb_get_args(M, "i", &n);
  char text[9];
  std::snprintf(text, sizeof(text), "%X", static_cast<unsigned>(n));
  return mrb_str_new_cstr(M, text);
}

}  // namespace

extern "C" void mrb_mruby_rpg2k_gem_init(mrb_state* M) {
  RClass* game = mrb_define_module(M, "Game");
  mrb_define_module_function(M, game, "var_op", var_op, MRB_ARGS_REQ(3));
  mrb_define_module_function(M, game, "mul_div", mul_div, MRB_ARGS_REQ(3));
  mrb_define_module_function(M, game, "exp_curve", exp_curve, MRB_ARGS_REQ(5));
  mrb_define_module_function(M, game, "maniac_math", maniac_math,
                             MRB_ARGS_REQ(5));
  mrb_define_module_function(M, game, "maniac_hex", maniac_hex,
                             MRB_ARGS_REQ(1));
}

extern "C" void mrb_mruby_rpg2k_gem_final(mrb_state* M) {}

/* ROM_SCHEMA under the compatibility layer (the mrbbc Wio build): every node of the tables, read through
 * LCF.rom_keys / LCF.rom_get, printed as rom_schema_dump.rb prints schema.rb (run_engine_units.sh compares the two). */
#include <stdio.h>
#include <string>
#include "mruby.h"
extern "C" void mrbbc_user_call(int id, MV *ret, MV *argv, MV *blk, long argc) { mrbbc_native_user_call(id, ret, argv, blk, argc); }
extern "C" void mrbbc_user_yield(MV *, const MV *, MV *, long) { abort(); }
extern "C" void mrb_mruby_lcf_gem_init(mrb_state *M);
extern const unsigned lcf_rom_node_count;
static mrb_state M;

static void put(std::string &out, mrb_value v) {
  char buf[40];
  if (mrb_nil_p(v)) out += "nil";
  else if (mrb_true_p(v)) out += "true";
  else if (mrb_false_p(v)) out += "false";
  else if (mrb_integer_p(v)) out += std::to_string((long long)mrb_integer(v));
  else if (mrb_symbol_p(v)) out += std::string(":") + nfcx_sym_name(mrb_symbol(v));
  else if (mrb_float_p(v)) { snprintf(buf, sizeof buf, "f%.9g", (double)mrb_float(v)); out += buf; }
  else if (mrb_string_p(v)) {
    out += 's';
    for (mrb_int i = 0; i < RSTRING_LEN(v); i++) { snprintf(buf, sizeof buf, "%02x", (unsigned char)RSTRING_PTR(v)[i]); out += buf; }
  } else if (mrb_array_p(v)) {
    out += '[';
    for (mrb_int i = 0; i < RARRAY_LEN(v); i++) { put(out, mrb_ary_entry(v, i)); out += ','; }
    out += ']';
  } else out += "?";
}

static void entry(MV *ret) {
  nfcx_state_init(&M);
  mrb_mruby_lcf_gem_init(&M);
  mrb_value lcf = mrb_obj_value(mrb_module_get(&M, "LCF"));
  for (unsigned n = 0; n < lcf_rom_node_count; n++) {
    mrb_value h = mrb_fixnum_value(-(mrb_int)(n + 1));
    mrb_value keys = mrb_funcall(&M, lcf, "rom_keys", 1, h);
    for (mrb_int i = 0; i < RARRAY_LEN(keys); i++) {
      mrb_value k = mrb_ary_entry(keys, i);
      std::string out = std::to_string(n) + " ";
      put(out, k);
      out += ' ';
      put(out, mrb_funcall(&M, lcf, "rom_get", 2, h, k));
      puts(out.c_str());
    }
  }
  *ret = mrb_nil_value();
}
int main(int argc, char **argv) { (void)argc; MV ret = {0}; mrbbc_progname = argv[0]; mrbbc_run(entry, &ret); return 0; }

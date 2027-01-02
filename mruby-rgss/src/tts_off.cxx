// Stand-in for tts.cxx in the builds that can never have a RGSS::Tts backend
// (every build but the desktop "host" one, see tools/rgss_tts_config.rb).
// mruby-rgss/mrbgem.rake compiles exactly one of the two. lib.cxx
// calls rgss_tts_define unconditionally, so this
// registers nothing: there is no RGSS::Tts constant, no native method, and no
// backend table in such a build.

#include <mruby.h>
#include <mruby/class.h>

#include "rgss_tts.hxx"

#ifndef MRB_NO_BOXING
// Defined in tts.cxx in the normal build; provide a harmless stub when TTS is
// opted out (RGSS_NO_TTS=1 swaps tts.cxx for this file).
extern "C" void rgss_tts_install_backend(const RgssTtsBackend* backend) {
  (void)backend;
}
#else
extern "C" void rgss_tts_install_backend(const RgssTtsBackend* backend) {
  (void)backend;
}
#endif

void rgss_tts_define(mrb_state* M, RClass* rgss) {
  (void)M;
  (void)rgss;
}

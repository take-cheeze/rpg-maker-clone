// Compile the awa-tts engine (embedded) into this translation unit.
// Kept separate so its defines don't leak into the rest of the build.
#ifndef AWA_EMBEDDED
#define AWA_EMBEDDED 1
#endif
#ifndef AWA_VOCODER_TIER
#define AWA_VOCODER_TIER 3
#endif
// awa-tts uses C++20 consteval; fall back for C++17 toolchains.
#if !defined(__cpp_consteval)
#define consteval constexpr
#endif
#include "../3rd/awa-tts/src/awa_tts.cpp"

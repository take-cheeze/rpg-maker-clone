// kome-tts backend init/shutdown (src/kome_tts_backend.cxx).
#ifndef RGSS_KOME_TTS_HXX
#define RGSS_KOME_TTS_HXX

#ifdef __cplusplus
extern "C" {
#endif

// Install a RGSS::Tts backend that shells out to a kome-tts binary.
// Safe when the binary is missing (becomes unavailable/no-op).
void rgss_kome_tts_init(const char* bin_path);
void rgss_kome_tts_shutdown(void);

#ifdef __cplusplus
}
#endif

#endif

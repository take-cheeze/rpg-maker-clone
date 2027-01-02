// awa-tts backend init/shutdown (src/awa_tts_backend.cxx).
#ifndef RGSS_AWA_TTS_HXX
#define RGSS_AWA_TTS_HXX

#ifdef __cplusplus
extern "C" {
#endif

// Load an awa-tts voice model (.a26/.k2fn/...) and install the RGSS::Tts
// backend. Safe to call when no model is present (becomes a no-op).
void rgss_awa_tts_init(const char* voice_model_path,
                       const char* g2p_model_path);
void rgss_awa_tts_shutdown(void);

#ifdef __cplusplus
}
#endif

#endif

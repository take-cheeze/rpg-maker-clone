#pragma once

// Installs RGSS::Audio for the Core's speaker: wio_audio.cxx's square-wave
// music plus the game's WAV sound effects, mixed into the DAC.
void m5core_audio_install();
// Stops the DAC and the mixer, returning when both have; then start them again.
void m5core_audio_pause();
void m5core_audio_resume();

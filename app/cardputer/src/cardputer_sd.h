// The microSD card (cardputer_sd.cxx).
#pragma once

#include <stddef.h>

constexpr const char* kCardMount = "/sdcard";
#define CARD_GAME_DIR "/sdcard/rpg2k"

// Idempotent; false without a readable FAT card.
bool cardputer_card_mount();
// Makes a FAT volume on the card, erasing it.
bool cardputer_card_format();
// One line on the card's size and first sector, for the host to show before
// anything is erased. The card must not be mounted.
void cardputer_card_describe(char* out, size_t cap);

// Converts the game's pictures on the card (picture_pack.h) when it has no
// current wio_bitmaps.bin (cardputer_cache.cxx).
void cardputer_pack_update();

// The microSD card (cardputer_sd.cxx).
#pragma once

#include <stddef.h>

constexpr const char* kCardMount = "/sdcard";

// Idempotent; false without a readable FAT card.
bool cardputer_card_mount();
// Makes a FAT volume on the card, erasing it.
bool cardputer_card_format();
// One line on the card's size and first sector, for the host to show before
// anything is erased. The card must not be mounted.
void cardputer_card_describe(char* out, size_t cap);

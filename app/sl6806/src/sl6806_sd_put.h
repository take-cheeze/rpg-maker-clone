// PUT (sl6806_sd.cxx): a new file in the game folder on the card, created
// whole: begin with its name and size, the data in order, then commit. 0 or
// -errno. The framework's order (sl6806_fat.h, WRITING) keeps the card safe
// if it stops part way.
#pragma once

#include <cstdint>

int sl6806_sd_put_begin(const char* name, uint32_t size);
int sl6806_sd_put_data(const uint8_t* data, uint32_t len);
int sl6806_sd_put_commit();

// The Cardputer ADV's pins and the two screens (README.md has the sources of
// the numbers).
#pragma once

#include <stdint.h>

// The built-in ST7789V2, 135x240 turned landscape. Its own bus: nothing else is
// on it.
constexpr int kLcdMosi = 35;
constexpr int kLcdSclk = 36;
constexpr int kLcdDc = 34;
constexpr int kLcdCs = 37;
constexpr int kLcdRst = 33;
constexpr int kLcdBacklight = 38;

// The microSD card and TERM512's ILI9341 share one bus (SPI2); each has its own
// chip select.
constexpr int kSpiMosi = 14;
constexpr int kSpiMiso = 39;
constexpr int kSpiSclk = 40;
constexpr int kSdCs = 12;
constexpr int kExtCs = 5;
constexpr int kExtDc = 6;
constexpr int kExtRst = 3;

// The keyboard's TCA8418 matrix controller, on the I2C bus the audio codec is
// also on.
constexpr int kI2cSda = 8;
constexpr int kI2cScl = 9;
constexpr int kKeyInt = 11;
constexpr uint8_t kTca8418Addr = 0x34;

enum class LcdKind { kSt7789Internal, kIli9341External };

#ifdef CARDPUTER_TERM512
constexpr LcdKind kScreen = LcdKind::kIli9341External;
constexpr int32_t kScreenW = 320;
constexpr int32_t kScreenH = 240;
#else
constexpr LcdKind kScreen = LcdKind::kSt7789Internal;
constexpr int32_t kScreenW = 240;
constexpr int32_t kScreenH = 135;
#endif

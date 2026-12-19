// The Cardputer ADV's pins and the two screens (README.md has the sources of
// the numbers).
#pragma once

#include <stdint.h>

enum class LcdKind { kSt7789Internal, kIli9341External };

#ifdef M5CORE
// M5Stack Core (app/m5core): the ILI9341 and the card share VSPI's pins. It is
// driven as TERM512's panel is; the built-in panel's pins are unused.
constexpr const char* kBoardName = "M5Stack Core";
constexpr int kLcdMosi = -1, kLcdSclk = -1, kLcdDc = -1, kLcdCs = -1,
              kLcdRst = -1, kLcdBacklight = -1;
constexpr int kSpiMosi = 23;
constexpr int kSpiMiso = 19;
constexpr int kSpiSclk = 18;
constexpr int kSdCs = 4;
constexpr int kExtCs = 14;
constexpr int kExtDc = 27;
constexpr int kExtRst = 33;
constexpr int kExtBacklight = 32;
// The panel is an ILI9342C, landscape as made: no row/column exchange.
constexpr uint8_t kExtMadctl = 0x08;
constexpr int kExtMhz = 40;  // the Core's own panel  // BGR
constexpr int kI2cSda = 21;
constexpr int kI2cScl = 22;
constexpr LcdKind kScreen = LcdKind::kIli9341External;
constexpr int32_t kScreenW = 320;
constexpr int32_t kScreenH = 240;
#else
constexpr const char* kBoardName = "Cardputer";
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
constexpr int kExtBacklight = -1;  // TERM512 powers its own
// ILI9341, 240x320 glass: MV|BGR is the landscape the TERM512 case holds it in.
constexpr uint8_t kExtMadctl = 0x28;
// AREA512 writes the ILI9341 at 20 MHz over the expansion header.
constexpr int kExtMhz = 20;

#ifdef CARDPUTER_TERM512
constexpr LcdKind kScreen = LcdKind::kIli9341External;
constexpr int32_t kScreenW = 320;
constexpr int32_t kScreenH = 240;
#else
constexpr LcdKind kScreen = LcdKind::kSt7789Internal;
constexpr int32_t kScreenW = 240;
constexpr int32_t kScreenH = 135;
#endif
#endif

// The Cardputer game firmware: plays the RPG2000/2003 game in /rpg2k on the
// microSD card. The steps are the Wio port's (wio_game.h): open the engine,
// load the game, step RPG2k#main_loop; a failure ends on the screen's red and
// in the log (USB serial/JTAG).

#include <stdio.h>

#include <mruby.h>

#include "cardputer_hw.h"
#include "cardputer_sd.h"
#include "cardputer_upload.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "wio.hxx"
#include "wio_game.h"
#include "wio_game_rom.h"

extern "C" unsigned rgss_wio_mrb_state_size(void);
const char* wio_game_files_begin();
#ifdef M5CORE
#include "m5core_power.h"
#endif
#if defined(M5CORE) || defined(C5_TOUCH_LCD28)
#include "m5core_audio.h"
#endif

namespace {

constexpr const char* kTag = "[Cardputer]";
// STACK: the engine's recursion (the conservative collector scans all of it)
// runs on this, from the internal heap.
constexpr uint32_t kEngineStackBytes = 48 * 1024;
constexpr uint16_t kWhite = 0xFFFF;
constexpr uint16_t kRed = 0xF800;
constexpr uint16_t kGrey = 0x8410;

int32_t g_status_y = 8;

void status(uint16_t colour, const char* text) {
  wio_display_text(160, g_status_y, colour, 320, text);
  g_status_y += 12;
  wio_logf("[Cardputer] %s\n", text);
}

[[noreturn]] void stop(const char* title, const char* detail) {
  wio_display_set_flush_hook(nullptr);
#if defined(M5CORE) || defined(C5_TOUCH_LCD28)
  m5core_audio_pause();  // the music would play on
#endif
  wio_display_text(160, 100, kRed, 320, title);
  wio_logf("[Cardputer] STOPPED: %s: %s (heap %u free, largest %u)\n", title,
           detail,
           static_cast<unsigned>(heap_caps_get_free_size(MALLOC_CAP_INTERNAL)),
           static_cast<unsigned>(
               heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL)));
  for (;;)
    vTaskDelay(pdMS_TO_TICKS(1000));
}

void engine_task(void*) {
  wio_input_init();
#ifdef M5CORE
  m5core_power_begin();
#endif
  if (!wio_display_begin(320, 240))
    stop("Cannot start", "the panel did not come up");
  char banner[48];
  snprintf(banner, sizeof(banner), "rpg2k on %s", kBoardName);
  status(kGrey, banner);
  if (rgss_wio_mrb_state_size() != sizeof(mrb_state))
    stop("Cannot start",
         "mrb_state differs between libmruby and the firmware: rebuild both");
  cardputer_upload_poll();
#if defined(M5CORE) || defined(C5_TOUCH_LCD28)
  m5core_audio_install();
#endif
  status(kWhite, wio_game_files_begin());
  if (!wio_game_rom_present())
    stop("No game",
         "put the game folder's contents in /rpg2k on a FAT32 microSD card");
  cardputer_pack_update();

  WioGameOptions opt;
  const char* step = "";
  mrb_state* M = wio_game_open(opt, &step);
  char text[200];
  if (!M)
    stop("Cannot start", "mrb_open_core failed: out of memory");
  if (M->exc) {
    wio_game_describe_exc(M, text, sizeof(text));
    stop(step, text);
  }
  status(kGrey, "Loading the game");
  if (!wio_game_new(M, opt, true)) {
    wio_game_describe_exc(M, text, sizeof(text));
    stop("RPG2k.new failed", text);
  }
  wio_logf("[Cardputer] game started, heap %u bytes free\n",
           static_cast<unsigned>(heap_caps_get_free_size(MALLOC_CAP_INTERNAL)));
  long frames = 0;
  char scene[64];
  for (;;) {
    if (!wio_game_frame(M)) {
      const bool exited = wio_game_exited(M);
      wio_game_describe_exc(M, text, sizeof(text));
      stop(exited ? "The game has ended" : "The game stopped", text);
    }
    if (wio_game_scene(M, scene, sizeof(scene)))
      wio_logf(
          "[Cardputer] frame %ld: scene %s, heap %u free\n", frames, scene,
          static_cast<unsigned>(heap_caps_get_free_size(MALLOC_CAP_INTERNAL)));
    ++frames;
#ifdef M5CORE
    m5core_power_poll();
#endif
    vTaskDelay(1);  // the idle task and the USB console get their share
  }
}

}  // namespace

extern "C" void app_main(void) {
  ESP_LOGI(kTag, "boot: %u bytes of internal heap free",
           static_cast<unsigned>(heap_caps_get_free_size(MALLOC_CAP_INTERNAL)));
  // The second core where there is one; the ESP32-C5 has only core 0.
  xTaskCreatePinnedToCore(engine_task, "rpg2k", kEngineStackBytes, nullptr, 5,
                          nullptr, portNUM_PROCESSORS - 1);
}

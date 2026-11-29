#include "window_title.hxx"

#include <SDL2/SDL.h>
#include <ng-log/logging.h>

namespace {

// The window the hook below retitles. Captured by window_title_install; the
// SDL window backend creates exactly one window and it outlives the run, so a
// file-scope pointer is enough (the hook has no argument to carry it in).
SDL_Window* g_window = nullptr;

// What the window is called before a game says otherwise, and again if one sets
// an empty title.
constexpr const char* kDefaultTitle = "RPG Maker Clone";

void set_sdl_window_title(const char* title) {
  if (g_window == nullptr)
    return;
  const bool named = title != nullptr && *title != '\0';
  SDL_SetWindowTitle(g_window, named ? title : kDefaultTitle);
  if (named)
    LOG(INFO) << "Window title: " << title;
}

}  // namespace

void window_title_install(SDL_Window* window) {
  g_window = window;
  window_title_set_hook(&set_sdl_window_title);
  // Name the window before any game is loaded, so a boot that never gets far
  // enough to read a title (or a project with none) is still identifiable.
  set_sdl_window_title(nullptr);
}

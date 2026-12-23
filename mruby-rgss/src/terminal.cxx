// The sixel/iTerm2 terminal backends (see include/terminal.hxx): a POSIX
// tty in raw mode, driven by a background std::thread writer. Neither exists
// on the PSP (pspdev's newlib has no termios/ioctl, and no proven std::thread
// support), the Wio Terminal (bare-metal Arduino, same story) or the Maix
// Amigo (bare-metal Arduino on the K210, same story), and mruby's build never
// offers the game a way to select this backend on any of those targets
// anyway (no --sixel/--iterm CLI, no controlling tty) -- so the whole real
// implementation below is compiled out there, the same way psp.cxx/wio.cxx
// are no-ops off their own target. Only rgss_terminal_poll's declared
// signature is required elsewhere (mruby-rgss/src/lib.cxx's input_poll calls
// it unconditionally on every target), so the #else branch stubs just that.
#if !defined(PSP_BUILD) && !defined(WIO_TERMINAL) && !defined(MAIX_BUILD)

#include "terminal.hxx"

#include "profiler.hxx"
#include "rgss_gfx_own.hxx"

#include <atomic>
#include <cerrno>
#include <condition_variable>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

#include <mruby.h>
#include <mruby/class.h>
#include <mruby/value.h>

namespace {

// RGSS::Input key ids (mirrors mruby-rgss/mrblib/lib.rb).
enum Key {
  KEY_UP = 0,
  KEY_DOWN = 1,
  KEY_LEFT = 2,
  KEY_RIGHT = 3,
  KEY_A = 4,
  KEY_B = 5,
  KEY_C = 6,
  KEY_L = 10,
  KEY_R = 11,
  KEY_SHIFT = 12,
  KEY_CTRL = 13,
  KEY_F5 = 15,
  KEY_F6 = 16,
  KEY_F7 = 17,
  KEY_F8 = 18,
  KEY_F9 = 19,
  KEY_F12 = 20,
  // RPG2003 Key Input Processing Numbers/Operators groups (RGSS::Input::N0..
  // PERIOD), used by Input Number and the numeric/operator key-input groups.
  // Like the F-keys, these were previously unbound on the terminal/sixel
  // backends; a keyboard (unlike the PSP/Wio button pads) can actually type
  // them, so they are bound here. See the key switch in terminal_poll.
  KEY_N0 = 21,
  KEY_N1 = 22,
  KEY_N2 = 23,
  KEY_N3 = 24,
  KEY_N4 = 25,
  KEY_N5 = 26,
  KEY_N6 = 27,
  KEY_N7 = 28,
  KEY_N8 = 29,
  KEY_N9 = 30,
  KEY_PLUS = 31,
  KEY_MINUS = 32,
  KEY_MULTIPLY = 33,
  KEY_DIVIDE = 34,
  KEY_PERIOD = 35,
};

// Terminals do not report key-release events, so a key is considered held for
// this long after the last byte that produced it was received.  Keeping this
// short makes menus responsive; the terminal's own auto-repeat sustains held
// movement keys.
constexpr uint32_t HOLD_MS = 150;

// ---------------------------------------------------------------------------
// Global backend state
// ---------------------------------------------------------------------------
bool g_active = false;
bool g_have_tty = false;
int g_scale = 1;
terminal_encode_fn g_encode = nullptr;
termios g_orig_termios;
bool g_termios_saved = false;

// The whole RGB565 picture the encoder reads, and the screen-sized strip the
// compositor draws it through.
std::vector<uint8_t> g_fb;
std::vector<uint16_t> g_strip;
int32_t g_w = 0, g_h = 0;
RgssOwnDisplay* g_disp = nullptr;

// Emit-rate statistics: how many bytes the active encoder pushes to the
// terminal, plus the fps-cap frame drops reported through profiler.hxx
// (profiler_total_frame_drops(), which is tracked unconditionally, not just
// under --profile). Recomputed about once a second and drawn on-screen just
// under the control legend.  On by default; toggled with --term_stats.
bool g_stats = true;
uint64_t g_stats_bytes = 0;   // bytes written to the terminal this interval
uint32_t g_stats_frames = 0;  // frames emitted this interval
uint32_t g_stats_last_ms = 0;
uint32_t g_stats_drops_mark = 0;  // profiler_total_frame_drops() at last report
bool g_stats_started = false;
std::string
    g_stats_line;  // last formatted report, drawn by terminal_append_stats

// ---------------------------------------------------------------------------
// Log console: a fixed block of rows above the image mirroring ng-log output.
// ---------------------------------------------------------------------------
// One captured log message: its ng-log severity (0=INFO..3=FATAL, selects the
// row colour) and the sanitised single-line text.
struct ConsoleLine {
  int severity = 0;
  std::string text;
};

bool g_console = false;  // wired to --term_console
// Reserved message rows, wired to --term_console_lines.
int g_console_lines = 5;
// A few more than g_console_lines are retained so raising the row count (or a
// burst arriving between frames) still has scrollback to show.
constexpr size_t CONSOLE_HISTORY = 256;
std::mutex g_console_mutex;  // guards g_console_buf (sink vs. render thread)
std::deque<ConsoleLine> g_console_buf;

struct KeyState {
  bool pressed = false;
  uint32_t expiry = 0;
};
// Sized to KEY_PERIOD + 1 -- the highest key id this backend can produce.
KeyState g_keys[36];

// ---------------------------------------------------------------------------
// Async stdout writer: a background thread drains queued frames so the frame
// hook (frame_done) returns without blocking on I/O.  The encoder builds its
// output string on the render thread and hands it to this queue.
// ---------------------------------------------------------------------------
// Encoder-stage accumulation: each terminal_write call appends to this buffer.
// Thread-safe because frame_done is called once per drawn frame and never
// reentrantly.
std::string g_encode_buf;  // only accessed while g_writer_mtx held

// Complete frames for the writer thread.
std::mutex g_writer_mtx;
std::condition_variable g_writer_cv;
std::deque<std::string> g_frame_queue;  // guarded by g_writer_mtx
std::atomic<bool> g_has_frame{false};   // true when a frame is enqueued
std::thread g_writer_thread;
std::atomic<bool> g_writer_running{false};

// Where terminal_write sends its bytes.  Null until a terminal display exists
// (and again once restore_terminal has torn the writer down), in which case
// terminal_write falls back to writing stdout directly.
using enqueue_fn = void (*)(const char* p, size_t n);
enqueue_fn g_enqueue = nullptr;

// Accumulate `n` bytes from `p` into g_encode_buf.  Called during encoding via
// terminal_write → g_enqueue.  All writes on the render thread; no contention.
void writer_enqueue(const char* p, size_t n) {
  if (!g_writer_running.load())
    return;
  std::lock_guard<std::mutex> lock(g_writer_mtx);
  g_encode_buf.append(p, n);
}

// Drain accumulated chunks into `out`, clearing g_encode_buf and signaling the
// writer thread.  Returns false if no frame was enqueued (writer busy or
// nothing to enqueue).
bool drain_and_enqueue(std::string& out) {
  std::lock_guard<std::mutex> lock(g_writer_mtx);
  out += std::move(g_encode_buf);
  g_encode_buf.clear();

  // Write encoder output to stdout — sixel/iterm encoders build their complete
  // frame in memory via terminal_write calls, all accumulated in g_encode_buf
  // which drain_and_exchange moved here on line ~128. The background writer
  // thread processes g_frame_queue asynchronously which may be delayed by the
  // game loop, so we must write directly to stdout regardless of queue
  // status. Every frame must be written — dropping it without output is a bug.

  // Move out from local variable (holds actual encoder output). Write directly
  // to stdout first — g_encode_buf was already moved above so flush_encoder_to_
  // stdout would find nothing in there. The sixel/iterm encoders need their
  // data written now, not later via an async writer thread that may be delayed.
  if (!out.empty()) {
    for (size_t off = 0; off < out.size();) {
      const ssize_t w =
          ::write(STDOUT_FILENO, out.data() + off, out.size() - off);
      if (w <= 0) {
        if (w < 0 && errno == EINTR)
          continue;
        break;
      }
      off += static_cast<size_t>(w);
    }
  }

  if (!g_has_frame.exchange(true)) {
    g_frame_queue.push_back(std::move(out));
    g_writer_cv.notify_one();
    // Clear has_frame immediately so the next drain_and_exchange call isn't
    // dropped into the out.clear() path without outputting.
    g_has_frame.store(false);
    return true;
  }
  // Writer busy — drop remaining in out (already written above) to avoid
  // unbounded growth, but output was already done on lines 143-153.
  return false;
}

void writer_entry() {
  while (g_writer_running.load()) {
    // Wait for a frame or shutdown signal.
    std::unique_lock<std::mutex> lock(g_writer_mtx);
    g_writer_cv.wait(
        lock, [&] { return g_has_frame.load() || !g_writer_running.load(); });

    if (!g_has_frame.load())
      continue;  // shutdown signal without frame
    g_has_frame.store(false);

    // Guard against empty queue (race between notification and push).
    while (g_has_frame.load() && !g_frame_queue.empty()) {
      const std::string frame = std::move(g_frame_queue.front());
      g_frame_queue.pop_front();
      lock.unlock();

      // Write to stdout (non-blocking, with EINTR retry).
      const char* p = frame.data();
      size_t n = frame.size();
      while (n > 0) {
        const ssize_t w = ::write(STDOUT_FILENO, p, n);
        if (w <= 0) {
          if (w < 0 && errno == EINTR)
            continue;
          if (w <= 0)
            break;
          p += w;
          n -= static_cast<size_t>(w);
        }
      }
      lock.lock();
    }
  }
}

// ---------------------------------------------------------------------------
// Time sources (the display needs a tick/delay source without SDL)
// ---------------------------------------------------------------------------
uint32_t now_ms() {
  timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return static_cast<uint32_t>(ts.tv_sec * 1000ULL + ts.tv_nsec / 1000000ULL);
}

void delay_ms(uint32_t ms) {
  timespec ts;
  ts.tv_sec = ms / 1000;
  ts.tv_nsec = static_cast<long>(ms % 1000) * 1000000L;
  nanosleep(&ts, nullptr);
}

// ---------------------------------------------------------------------------
// Terminal handling
// ---------------------------------------------------------------------------
void show_cursor() {
  static const char seq[] = "\x1b[?25h";
  terminal_write(seq, sizeof(seq) - 1);
}

// True once the alternate screen buffer has been entered, so teardown only
// leaves it if init actually switched to it.
bool g_alt_screen = false;

void restore_terminal() {
  // Shut down the async writer so it stops interleaving writes with our
  // teardown.
  if (g_writer_running.exchange(false)) {
    g_writer_cv.notify_one();
    if (g_writer_thread.joinable())
      g_writer_thread.join();
  }

  // Send the teardown sequences below straight to stdout.  They must not go
  // through the writer any more: writer_enqueue drops everything once
  // g_writer_running is false (just cleared above), and even before that it
  // only appends to g_encode_buf, which nothing drains after the last frame --
  // either way the show-cursor and leave-alt-screen bytes would never reach the
  // terminal, leaving the shell with an invisible cursor on the alternate
  // screen.
  g_enqueue = nullptr;

  // Undo the visual state first (while still in raw mode), then hand the
  // terminal back to the shell.  Leaving the alternate screen buffer restores
  // the exact pre-game screen contents and cursor position; the explicit
  // erase covers the few terminals that keep image output in a layer that
  // survives the screen switch.
  show_cursor();
  if (g_alt_screen) {
    static const char leave_alt[] = "\x1b[2J\x1b[?1049l";
    terminal_write(leave_alt, sizeof(leave_alt) - 1);
    g_alt_screen = false;
  }
  if (g_termios_saved) {
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &g_orig_termios);
    g_termios_saved = false;
  }
}

void signal_handler(int sig) {
  restore_terminal();
  // Re-raise with the default handler so the exit status reflects the signal.
  signal(sig, SIG_DFL);
  raise(sig);
}

void init_terminal() {
  g_have_tty = isatty(STDIN_FILENO);
  if (g_have_tty && tcgetattr(STDIN_FILENO, &g_orig_termios) == 0) {
    g_termios_saved = true;
    termios raw = g_orig_termios;
    // Raw-ish mode: no line buffering, no echo, no signal generation (so we
    // can read Ctrl-C ourselves), non-blocking reads.
    raw.c_lflag &= ~(ICANON | ECHO | ISIG);
    raw.c_iflag &= ~(IXON | ICRNL);
    raw.c_cc[VMIN] = 0;
    raw.c_cc[VTIME] = 0;
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw);
  }

  std::atexit(restore_terminal);
  for (int sig : {SIGINT, SIGTERM, SIGHUP, SIGQUIT})
    signal(sig, signal_handler);

  // Switch to the alternate screen buffer so the game does not scribble image
  // data over the user's shell history; leaving it on exit restores what was
  // there before.  Images painted here belong to the alt buffer and are
  // discarded on switch-back in the common terminals (xterm, foot, WezTerm,
  // mlterm, ...).
  static const char enter_alt[] = "\x1b[?1049h";
  terminal_write(enter_alt, sizeof(enter_alt) - 1);
  g_alt_screen = true;

  static const char hide_cursor[] = "\x1b[?25l";
  terminal_write(hide_cursor, sizeof(hide_cursor) - 1);

  // Start the background writer thread. Spin until it is ready so flush_cb
  // never races a not-yet-running queue consumer. Do NOT signal has_frame here:
  // there are no frames yet; just start the thread and let flush_cb signal when
  // real data arrives.
  g_writer_running.store(true);
  {
    std::unique_lock<std::mutex> lock(g_writer_mtx);
    g_has_frame.store(false);
    g_frame_queue.clear();
    g_writer_thread = std::thread(writer_entry);
  }
}

// Once per ~second, recompute the emit rate (bytes the encoder pushed to the
// terminal) into g_stats_line and reset the interval counters.  The line is
// drawn into each frame by terminal_append_stats, so it never lands in the
// stdout image stream or scrolls the alternate screen.
void maybe_report_stats(uint32_t now) {
  if (!g_stats)
    return;
  if (!g_stats_started) {  // anchor the first interval; don't report a partial
    g_stats_started = true;
    g_stats_last_ms = now;
    g_stats_drops_mark = profiler_total_frame_drops();
    return;
  }
  const uint32_t dt = now - g_stats_last_ms;
  if (dt < 1000)
    return;
  const double secs = dt / 1000.0;
  const double mbps = static_cast<double>(g_stats_bytes) / secs / (1024 * 1024);
  const double fps = g_stats_frames / secs;
  const double kb_per_frame =
      g_stats_frames
          ? static_cast<double>(g_stats_bytes) / g_stats_frames / 1024.0
          : 0.0;
  const uint32_t total_drops = profiler_total_frame_drops();
  const uint32_t drops = total_drops - g_stats_drops_mark;
  char buf[160];
  std::snprintf(buf, sizeof(buf),
                "term_stats: %.1f KB/frame  %.2f MB/s  %.1f fps  drops=%u",
                kb_per_frame, mbps, fps, drops);
  g_stats_line.assign(buf);
  g_stats_bytes = 0;
  g_stats_frames = 0;
  g_stats_last_ms = now;
  g_stats_drops_mark = total_drops;
}

// Current terminal width in columns, so console rows can be truncated to avoid
// line-wrap (which would push the game image down a row).  Falls back to 80
// when the size is unknown (e.g. output is not a tty).
int term_cols() {
  winsize ws{};
  if (ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0)
    return ws.ws_col;
  return 80;
}

// Append `msg` (length `n`) to `out` as a single printable line: control bytes
// (newlines, tabs, ...) become spaces so one log entry never spans rows.
void append_sanitised(std::string& out, const char* msg, size_t n) {
  if (!msg)
    return;
  out.reserve(out.size() + n);
  for (size_t i = 0; i < n; ++i) {
    const unsigned char c = static_cast<unsigned char>(msg[i]);
    out += (c < 0x20 || c == 0x7f) ? ' ' : static_cast<char>(c);
  }
}

// SGR foreground colour for a log row, keyed by ng-log severity.  INFO is dim
// so it recedes; warnings/errors escalate to yellow/red so they stand out.
const char* severity_color(int severity) {
  switch (severity) {
    case 1:
      return "\x1b[33m";  // WARNING -> yellow
    case 2:
      return "\x1b[31m";  // ERROR -> red
    case 3:
      return "\x1b[1;31m";  // FATAL -> bold red
    default:
      return "\x1b[2m";  // INFO -> dim
  }
}

// The compositor's areas land in the whole-screen frame; once a draw is done
// the frame goes to the encoder.
void flush(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  for (int32_t r = 0; r < h; ++r)
    std::memcpy(
        &g_fb[(static_cast<size_t>(y + r) * g_w + x) * sizeof(uint16_t)],
        px + static_cast<size_t>(r) * w, static_cast<size_t>(w) * 2);
}

// At the compositor's refresh period: a terminal cannot take every frame, and
// encoding one holds up the game.
constexpr uint32_t kRefreshMs = 33;
uint16_t* framebuffer() {
  static uint32_t last = 0;
  const uint32_t now = now_ms();
  if (now - last < kRefreshMs)
    return nullptr;
  last = now;
  return reinterpret_cast<uint16_t*>(g_fb.data());
}

void frame_done() {
  if (!g_encode)
    return;
  g_encode(g_w, g_h, g_scale, reinterpret_cast<const uint16_t*>(g_fb.data()));
  ++g_stats_frames;
  maybe_report_stats(now_ms());

  // Hand the accumulated frame to the writer thread so the draw returns
  // without blocking on I/O.  If the writer is still busy with a previous
  // frame, discard this one (the encoder already ran and updated g_fb).
  std::string frame;
  drain_and_enqueue(frame);
}

// ---------------------------------------------------------------------------
// Keyboard input
// ---------------------------------------------------------------------------
void send_key(mrb_state* M, int key, bool press) {
  RClass* rgss = mrb_module_get_id(M, MRB_SYM(RGSS));
  if (!rgss)
    return;
  RClass* input = mrb_module_get_under_id(M, rgss, MRB_SYM(Input));
  if (!input)
    return;
  mrb_funcall_id(M, mrb_obj_value(input),
                 press ? MRB_SYM(press) : MRB_SYM(release), 1,
                 mrb_fixnum_value(key));
}

void hold_key(mrb_state* M, int key, uint32_t now) {
  if (key < 0)
    return;
  if (!g_keys[key].pressed) {
    g_keys[key].pressed = true;
    send_key(M, key, true);
  }
  g_keys[key].expiry = now + HOLD_MS;
}

}  // namespace

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------
void terminal_set_stats(bool enabled) {
  g_stats = enabled;
}

void terminal_append_legend(std::string& s) {
  // Reserve the top text row for a one-line key reference, then start the image
  // one row lower.  Terminals place the frame at the current cursor position,
  // so drawing the legend first (and emitting CR/LF) pins it above the picture
  // where it can never be overdrawn -- unlike positioning it after the image,
  // whose end-cursor location is not portable and left the legend overlapping
  // the bottom of the frame.  \x1b[K clears any stale text from the previous
  // frame; reverse video (SGR 7) renders the row as a status bar that stays
  // legible on any terminal background -- a dim foreground (SGR 2) was too
  // faint to read on light themes.
  s += "\x1b[K\x1b[7m";
  s += "Move: Arrows/WASD  OK: Z/Enter/Space  Cancel: X/Esc  A: C  L/R: L/R  "
       "Quit: Q  Debug(testplay): T=Ctrl F=Shift F9  Bug report: F8";
  s += "\x1b[0m\r\n";
}

void terminal_append_stats(std::string& s) {
  // Draw the emit-rate report on its own row just under the legend, using the
  // same cursor-home overdraw model so it refreshes in place instead of
  // scrolling the alternate screen (the reason the old stderr print was
  // dropped).  No-op when stats are disabled so the row is not reserved.  The
  // row is always emitted once stats are on -- with a placeholder for the first
  // second before a rate has been measured -- so the image never shifts down a
  // row when the first sample arrives.  Reverse video (SGR 7) matches the
  // legend so both stay legible on any terminal background.
  if (!g_stats)
    return;
  s += "\x1b[K\x1b[7m";
  s += g_stats_line.empty() ? "term_stats: measuring..." : g_stats_line;
  s += "\x1b[0m\r\n";
}

void terminal_set_console(bool enabled, int lines) {
  g_console = enabled;
  g_console_lines = lines < 1 ? 1 : lines;
}

void terminal_console_push(int severity,
                           const char* file,
                           int line,
                           const char* msg,
                           size_t msg_len) {
  ConsoleLine entry;
  entry.severity = severity;
  // Prefix with the source location (as ng-log's own format does) so the
  // console is useful for tracing where a message came from.
  if (file && *file) {
    entry.text += file;
    entry.text += ':';
    entry.text += std::to_string(line);
    entry.text += "] ";
  }
  append_sanitised(entry.text, msg, msg_len);

  std::lock_guard<std::mutex> lock(g_console_mutex);
  g_console_buf.push_back(std::move(entry));
  while (g_console_buf.size() > CONSOLE_HISTORY)
    g_console_buf.pop_front();
}

void terminal_append_console(std::string& s) {
  // Reserve a fixed block (header + g_console_lines rows) regardless of how
  // many messages exist, so the image never shifts as logs arrive: empty slots
  // are drawn as blank cleared rows.  The newest messages sit at the bottom of
  // the block, right above the image, tailing like a real console.  Same
  // cursor-home overdraw + reverse-video header style as the legend/stats rows.
  if (!g_console)
    return;

  const int cols = term_cols();

  s += "\x1b[K\x1b[7m";
  s += "ng-log console";
  s += "\x1b[0m\r\n";

  std::lock_guard<std::mutex> lock(g_console_mutex);
  const int have = static_cast<int>(g_console_buf.size());
  const int shown = have < g_console_lines ? have : g_console_lines;
  const int blank = g_console_lines - shown;
  const int first = have - shown;  // index of the oldest shown message

  for (int row = 0; row < g_console_lines; ++row) {
    s += "\x1b[K";  // clear the whole row first (cursor is at column 0)
    if (row < blank) {
      s += "\r\n";  // no message yet for this slot
      continue;
    }
    const ConsoleLine& entry = g_console_buf[first + (row - blank)];
    s += severity_color(entry.severity);
    // Truncate to the terminal width so a long line cannot wrap and push the
    // image down.  Colour escapes have zero display width, so only the visible
    // text is measured.
    if (cols > 0 && static_cast<int>(entry.text.size()) > cols)
      s.append(entry.text, 0, static_cast<size_t>(cols));
    else
      s += entry.text;
    s += "\x1b[0m\r\n";
  }
}

void terminal_write(const char* p, size_t n) {
  if (g_stats)
    g_stats_bytes += n;
  if (g_enqueue) {
    g_enqueue(p, n);
    return;
  }
  while (n > 0) {
    const ssize_t w = ::write(STDOUT_FILENO, p, n);
    if (w <= 0) {
      if (w < 0 && errno == EINTR)
        continue;
      break;
    }
    p += w;
    n -= static_cast<size_t>(w);
  }
}

// Exported so the mruby-rgss gem (Graphics.update) can drive input polling
// without a compile-time dependency on this translation unit.
extern "C" void rgss_terminal_poll(mrb_state* M) {
  terminal_poll(M);
}

void terminal_poll(mrb_state* M) {
  if (!g_active || !g_have_tty)
    return;

  const uint32_t now = now_ms();

  std::vector<char> buf;
  char chunk[64];
  for (;;) {
    const ssize_t n = ::read(STDIN_FILENO, chunk, sizeof(chunk));
    if (n <= 0)
      break;
    buf.insert(buf.end(), chunk, chunk + n);
    if (static_cast<size_t>(n) < sizeof(chunk))
      break;
  }

  for (size_t i = 0; i < buf.size();) {
    const unsigned char c = static_cast<unsigned char>(buf[i]);
    if (c == 0x1b && i + 2 < buf.size() && buf[i + 1] == '[') {
      // F5-F9 and F12 -- RGSS::Input::F5..F9/F12, the same ids the SDL
      // desktop backend binds (src/sdl_input.cxx's map_key); F9 is RPG_RT's
      // debug-menu hotkey, F12 is return-to-title, F8 is this engine's own
      // bug-report dump (read by mruby-rpg2k's Scene::Map and main_loop), and
      // F5-F7 stand ready for whatever wants them next -- all six arrive as a
      // multi-digit CSI sequence terminated by '~' (`ESC [ 15 ~` .. `ESC [ 20
      // ~`, `ESC [ 24 ~` in xterm and its descendants: foot, alacritty,
      // kitty, gnome-terminal, wezterm, tmux, ...), unlike the single-letter
      // arrow sequences below. F10/F11 are deliberately left out: xterm's own
      // `ESC [ 21 ~` clashes with a real F10 in some terminals (it also sends
      // a menu-bar toggle), and neither id is bound to anything in
      // RGSS::Input today.
      if (buf[i + 2] >= '0' && buf[i + 2] <= '9') {
        size_t j = i + 2;
        int value = 0;
        while (j < buf.size() && buf[j] >= '0' && buf[j] <= '9') {
          value = value * 10 + (buf[j] - '0');
          ++j;
        }
        if (j < buf.size() && buf[j] == '~') {
          switch (value) {
            case 15:
              hold_key(M, KEY_F5, now);
              break;
            case 17:
              hold_key(M, KEY_F6, now);
              break;
            case 18:
              hold_key(M, KEY_F7, now);
              break;
            case 19:
              hold_key(M, KEY_F8, now);
              break;
            case 20:
              hold_key(M, KEY_F9, now);
              break;
            case 24:
              hold_key(M, KEY_F12, now);
              break;
            default:
              break;
          }
          i = j + 1;
        } else {
          // No terminating '~' buffered yet; drop the digits read so far
          // rather than replaying them through the plain-character switch.
          i = j;
        }
        continue;
      }

      switch (buf[i + 2]) {
        case 'A':
          hold_key(M, KEY_UP, now);
          break;
        case 'B':
          hold_key(M, KEY_DOWN, now);
          break;
        case 'C':
          hold_key(M, KEY_RIGHT, now);
          break;
        case 'D':
          hold_key(M, KEY_LEFT, now);
          break;
        default:
          break;
      }
      i += 3;
      continue;
    }

    switch (c) {
      case 'w':
      case 'W':
        hold_key(M, KEY_UP, now);
        break;
      case 's':
      case 'S':
        hold_key(M, KEY_DOWN, now);
        break;
      case 'a':
      case 'A':
        hold_key(M, KEY_LEFT, now);
        break;
      case 'd':
      case 'D':
        hold_key(M, KEY_RIGHT, now);
        break;
      case 'z':
      case 'Z':
      case '\r':
      case '\n':
      case ' ':
        hold_key(M, KEY_C, now);
        break;
      case 'x':
      case 'X':
      case 0x1b:  // 'x' or bare ESC = cancel
        hold_key(M, KEY_B, now);
        break;
      case 'c':
      case 'C':
        hold_key(M, KEY_A, now);
        break;
      // Numeric keypad digits (Input Number, the Numbers key-input group). A
      // raw terminal delivers the digit byte directly, so these bind the same
      // way as on the SDL desktop backend, where the row and numpad digits both
      // feed the matching id.
      case '0':
        hold_key(M, KEY_N0, now);
        break;
      case '1':
        hold_key(M, KEY_N1, now);
        break;
      case '2':
        hold_key(M, KEY_N2, now);
        break;
      case '3':
        hold_key(M, KEY_N3, now);
        break;
      case '4':
        hold_key(M, KEY_N4, now);
        break;
      case '5':
        hold_key(M, KEY_N5, now);
        break;
      case '6':
        hold_key(M, KEY_N6, now);
        break;
      case '7':
        hold_key(M, KEY_N7, now);
        break;
      case '8':
        hold_key(M, KEY_N8, now);
        break;
      case '9':
        hold_key(M, KEY_N9, now);
        break;
      // Math operators (the Operators key-input group). These arrive as the
      // shifted/standalone character byte in raw mode: '+'/'*' from the shifted
      // '='/'"'/'8' chords, the rest as their own key.
      case '+':
        hold_key(M, KEY_PLUS, now);
        break;
      case '-':
        hold_key(M, KEY_MINUS, now);
        break;
      case '*':
        hold_key(M, KEY_MULTIPLY, now);
        break;
      case '/':
        hold_key(M, KEY_DIVIDE, now);
        break;
      case '.':
        hold_key(M, KEY_PERIOD, now);
        break;
      // A raw terminal cannot tell a genuine Ctrl/Shift modifier apart from
      // an ordinary keypress for most of these bindings (Ctrl-<letter> is
      // already its own control byte -- Ctrl-C above is bound to quit -- and
      // Shift-<letter> only changes case, already treated the same as
      // unshifted throughout this switch), so Ctrl and Shift's *held* debug
      // behaviour (RGSS::Input::CTRL / SHIFT, see mruby-rpg2k's
      // Scene::Map#debug_through? and #drive_text_message) gets its own
      // dedicated key here instead, following the same hold-to-repeat model
      // as the movement keys above (the terminal's own auto-repeat, plus
      // hold_key's HOLD_MS grace window, are what make "held" work at all in
      // a backend with no key-release events).
      case 't':
      case 'T':
        hold_key(M, KEY_CTRL, now);
        break;
      case 'f':
      case 'F':
        hold_key(M, KEY_SHIFT, now);
        break;
      // L/R (shoulder-button paging: DebugMenu's own page/block jumps, the
      // debug editors' layer/mode switches, shop and formation-change
      // scrolling, ...) had no terminal binding at all until this -- unlike
      // Ctrl/Shift above there is no modifier ambiguity to work around here,
      // this was simply never wired up. The SDL backend's own default
      // (Q/PageUp for L, W/PageDown for R, matching RPG Maker XP's own
      // keyboard layout) doesn't carry over: Q already means quit and W
      // already means Up in this backend's own WASD-for-arrows scheme, so L
      // and R get their own literal letters instead, both otherwise unused
      // here.
      case 'l':
      case 'L':
        hold_key(M, KEY_L, now);
        break;
      case 'r':
      case 'R':
        hold_key(M, KEY_R, now);
        break;
      case 'q':
      case 0x03:  // 'q' or Ctrl-C = quit
        restore_terminal();
        std::exit(0);
        break;
      default:
        break;
    }
    ++i;
  }

  // Auto-release keys whose hold window has elapsed.
  for (int k = 0; k < static_cast<int>(sizeof(g_keys) / sizeof(g_keys[0]));
       ++k) {
    if (g_keys[k].pressed &&
        static_cast<int32_t>(now - g_keys[k].expiry) >= 0) {
      g_keys[k].pressed = false;
      send_key(M, k, false);
    }
  }
}

RgssOwnDisplay* terminal_display_create(int32_t hor_res,
                                        int32_t ver_res,
                                        int scale,
                                        terminal_encode_fn encode) {
  g_scale = scale < 1 ? 1 : scale;
  g_encode = encode;
  g_w = hor_res;
  g_h = ver_res;
  g_fb.assign(static_cast<size_t>(hor_res) * ver_res * sizeof(uint16_t), 0);
  g_strip.assign(static_cast<size_t>(hor_res) * ver_res, 0);

  // A whole-screen redraw on any change: an encoder sends whole frames
  // anyway.
  RgssOwnConfig cfg{};
  cfg.width = hor_res;
  cfg.height = ver_res;
  cfg.strip = g_strip.data();
  cfg.strip_px = g_strip.size();
  cfg.flush = flush;
  cfg.frame_done = frame_done;
  cfg.framebuffer = framebuffer;
  cfg.tick_ms = now_ms;
  cfg.delay_ms = delay_ms;
  cfg.refresh_period_ms = kRefreshMs;
  cfg.full_refresh = true;
  RgssOwnDisplay* disp = rgss_own_display_create(&cfg);
  if (!disp)
    return nullptr;
  g_disp = disp;

  init_terminal();
  // Wire the encoder output through our async writer.
  g_enqueue = writer_enqueue;
  g_active = true;
  return disp;
}

void terminal_display_set_resolution(int32_t width, int32_t height) {
  if (!g_disp || (width == g_w && height == g_h))
    return;
  g_w = width;
  g_h = height;
  g_fb.assign(static_cast<size_t>(width) * height * sizeof(uint16_t), 0);
  g_strip.assign(static_cast<size_t>(width) * height, 0);
  rgss_own_set_size(g_disp, width, height, g_strip.data(), g_strip.size());
}

#else  // PSP_BUILD || WIO_TERMINAL || MAIX_BUILD

struct mrb_state;

// No terminal backend exists on this target (see the file-level comment) and
// nothing on it can select one, so there is never anything to drain.
extern "C" void rgss_terminal_poll(mrb_state*) {}

#endif  // !PSP_BUILD && !WIO_TERMINAL && !MAIX_BUILD

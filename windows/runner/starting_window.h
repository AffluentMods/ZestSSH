#ifndef RUNNER_STARTING_WINDOW_H_
#define RUNNER_STARTING_WINDOW_H_

#include <string>

// The small window in the middle of the screen while ZestSSH starts, and
// while an update installs (windows/updating): a terminal that types each
// real step of the start as it happens, "ok" beside each one done, an orange
// cursor on the one under way.
//
// It runs on a thread of its own, so it keeps moving while the main thread
// loads the Flutter engine. Nothing of it shows where the start is quick: it
// appears only once [Options::delay_ms] has passed without End(), and once on
// screen it stays at least a moment, so it never flashes. With the system's
// animations off (Settings > Accessibility > Visual effects) it types and
// fades nothing: lines appear whole and the cursor stays still.
//
// Every function is safe to call from any thread, before Start() and after
// End() (then it does nothing).
namespace starting_window {

struct Options {
  // The bold name at the top left ("ZestSSH").
  std::wstring title = L"ZestSSH";
  // At the top right, in the terminal's font: the version, or an update's
  // "5.0.0 -> 5.0.1".
  std::wstring corner;
  // The first line, typed as a command at a prompt ("zestssh").
  std::wstring command = L"zestssh";
  // How long the start may take before the window appears at all.
  int delay_ms = 400;
  // A bar along the bottom for [Progress] (an update's install).
  bool progress_bar = false;
  // The terminal font's file, read into memory (never held open: an update
  // replaces it). Empty or unreadable: Cascadia Mono, then Consolas.
  std::wstring mono_font_file;
};

void Start(const Options& options);

// A new step under way: the one before it is done ("ok").
void Step(const std::wstring& text);

// The step under way went wrong: marked with "!" in red, and nothing after it.
void Fail(const std::wstring& text);

// The bar's fill, 0 to 1 (with Options::progress_bar).
void Progress(double fraction);

// The app's window is on screen (or the update is over): the last step is
// done and the window fades away. Where it never appeared, it never will.
void End();

// Waits for the window to be gone (End() first). For the update's program,
// which has nothing else to do.
void WaitUntilGone();

}  // namespace starting_window

#endif  // RUNNER_STARTING_WINDOW_H_

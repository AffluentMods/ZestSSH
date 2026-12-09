// The Windows runner's screen_texture_marks.cpp (what Dart tells the engine a
// screen's frame is ready through), built on its own with an engine played
// here, and driven by test/windows_runner/screen_texture_marks_runner_test.dart.
//
//   harness.exe            runs the checks; exit code 0 where all hold

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <thread>
#include <vector>

#include "screen_texture_marks.h"

namespace {

int g_failures = 0;

void Check(bool ok, const char* what) {
  std::printf("%s: %s\n", ok ? "ok" : "FAILED", what);
  if (!ok) {
    ++g_failures;
  }
}

// An engine's texture registrar, played: what it was told, and whether it is
// still there (a mark that reaches one that is gone is the fault).
struct Engine {
  bool alive = true;
  std::vector<int64_t> marked;
  int reached_gone = 0;
};

bool PlayedMark(void* textures, int64_t texture) {
  auto* engine = static_cast<Engine*>(textures);
  if (!engine->alive) {
    ++engine->reached_gone;
    return false;
  }
  engine->marked.push_back(texture);
  return true;
}

void* AsPointer(int64_t token) {
  return reinterpret_cast<void*>(static_cast<intptr_t>(token));
}

}  // namespace

int main() {
  using namespace screen_texture_marks;

  Engine engine;
  const int64_t token = Open(&engine, &PlayedMark);
  Check(token != 0, "a token is never 0 (Dart takes 0 as none)");
  Check(reinterpret_cast<intptr_t>(AsPointer(token)) !=
            reinterpret_cast<intptr_t>(&engine),
        "the token is not the engine's registrar");

  Check(!Mark(AsPointer(token), 7), "a texture not registered: not marked");
  Allow(token, 7, true);
  Check(Mark(AsPointer(token), 7), "a registered texture: marked");
  Check(engine.marked.size() == 1 && engine.marked[0] == 7,
        "the engine is told of that texture");

  Allow(token, 7, false);
  Check(!Mark(AsPointer(token), 7), "an unregistered texture: not marked");
  Check(engine.marked.size() == 1, "the engine is not told of it");

  Check(!Mark(AsPointer(token + 1000), 7), "a token never handed out: nothing");
  Check(!Mark(nullptr, 7), "no token: nothing");

  // The engine stops: its plugin's token goes first (the registrar's
  // destruction handler), then the engine. A mark after that reaches nothing.
  Allow(token, 8, true);
  Close(token);
  engine.alive = false;
  Check(!Mark(AsPointer(token), 8), "after the engine stopped: not marked");
  Check(engine.reached_gone == 0, "nothing reached the engine that is gone");

  // A second engine (a window with an engine of its own): a token of its own,
  // never the first one's again.
  Engine second;
  const int64_t token2 = Open(&second, &PlayedMark);
  Check(token2 != token, "a token is not reused");
  Allow(token2, 8, true);
  Check(!Mark(AsPointer(token), 8), "the closed token stays closed");
  Check(Mark(AsPointer(token2), 8) && second.marked.size() == 1,
        "the second engine's texture is marked through its own token");

  // Marks from another thread while the engine goes: none reaches it once its
  // token is closed.
  Engine third;
  const int64_t token3 = Open(&third, &PlayedMark);
  Allow(token3, 1, true);
  std::atomic<bool> stop{false};
  std::atomic<int> after_close_true{0};
  std::atomic<bool> closed{false};
  std::thread dart([&] {
    while (!stop.load()) {
      const bool was_closed = closed.load();
      const bool told = Mark(AsPointer(token3), 1);
      if (told && was_closed) ++after_close_true;
    }
  });
  std::this_thread::sleep_for(std::chrono::milliseconds(20));
  Close(token3);
  closed = true;
  third.alive = false;
  std::this_thread::sleep_for(std::chrono::milliseconds(20));
  stop = true;
  dart.join();
  Check(third.reached_gone == 0, "marks racing the close: none reached the engine that is gone");
  Check(after_close_true.load() == 0, "marks after the close: all said false");
  Check(!third.marked.empty(), "marks before the close reached the engine");

  Close(token2);
  if (g_failures == 0) std::printf("all hold\n");
  return g_failures == 0 ? 0 : 1;
}

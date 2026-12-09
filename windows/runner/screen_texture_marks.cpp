#include "screen_texture_marks.h"

#include <map>
#include <mutex>
#include <set>

namespace screen_texture_marks {

namespace {

struct Target {
  void* textures = nullptr;
  EngineMark mark = nullptr;
  std::set<int64_t> allowed;
};

// Dart marks on its own thread; plugins come and go on the platform thread.
// Never destroyed: a mark may come while the process ends.
std::mutex& Lock() {
  static auto* lock = new std::mutex();
  return *lock;
}

std::map<int64_t, Target>& Targets() {
  static auto* targets = new std::map<int64_t, Target>();
  return *targets;
}

int64_t g_next = 1;

}  // namespace

int64_t Open(void* textures, EngineMark mark) {
  std::lock_guard<std::mutex> lock(Lock());
  const int64_t token = g_next++;
  Target& target = Targets()[token];
  target.textures = textures;
  target.mark = mark;
  return token;
}

void Close(int64_t token) {
  std::lock_guard<std::mutex> lock(Lock());
  Targets().erase(token);
}

void Allow(int64_t token, int64_t texture, bool allowed) {
  std::lock_guard<std::mutex> lock(Lock());
  auto it = Targets().find(token);
  if (it == Targets().end()) return;
  if (allowed) {
    it->second.allowed.insert(texture);
  } else {
    it->second.allowed.erase(texture);
  }
}

bool Mark(void* token, int64_t texture) {
  std::lock_guard<std::mutex> lock(Lock());
  auto it = Targets().find(
      static_cast<int64_t>(reinterpret_cast<intptr_t>(token)));
  if (it == Targets().end() || it->second.textures == nullptr ||
      it->second.mark == nullptr || it->second.allowed.count(texture) == 0) {
    return false;
  }
  // Under the lock: the engine is not let go (Close) while it is told.
  return it->second.mark(it->second.textures, texture);
}

}  // namespace screen_texture_marks

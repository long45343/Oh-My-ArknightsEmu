// 音频 HAL 的“保持打开”垫片（LD_PRELOAD）。
//
// 目的：guest 的音频 HAL（android.hardware.audio.service-aidl.example）每次播放都
// 对 /dev/snd/pcm* 做 open → 写 → close，一次只播 40ms 就把流关掉，重开要等 50ms，
// 听感就是“一段一段”。
//
// 做法：拦截 open/openat。第一次打开真实设备后把 fd 记住，之后再打开同一路径时
// 返回 dup() 出来的副本。HAL 照常 close，关掉的只是副本，真正的设备句柄留在本库里，
// 于是下一次“打开”不需要重新走驱动的完整建流流程。
//
// 只影响 /dev/snd/pcm* 路径，其它 open 原样透传。
#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <stdarg.h>
#include <string.h>
#include <unistd.h>

#include <mutex>
#include <unordered_map>
#include <string>

namespace {

using OpenFn = int (*)(const char*, int, ...);
using OpenatFn = int (*)(int, const char*, int, ...);

std::mutex g_mutex;
std::unordered_map<std::string, int>* g_fds = nullptr;  // 真实设备 fd，永不关闭

bool IsPcmPath(const char* path) {
  return path != nullptr && strncmp(path, "/dev/snd/pcm", 12) == 0;
}

int CacheAndDup(const char* path, int real_fd) {
  if (real_fd < 0) {
    return real_fd;
  }
  std::lock_guard<std::mutex> lock(g_mutex);
  if (g_fds == nullptr) {
    g_fds = new std::unordered_map<std::string, int>();
  }
  auto it = g_fds->find(path);
  if (it != g_fds->end()) {
    // 已经有了真实句柄：本次的打开结果丢掉，返回副本。
    close(real_fd);
    return dup(it->second);
  }
  (*g_fds)[path] = real_fd;  // 保留这份，永不关闭
  return dup(real_fd);
}

}  // namespace

extern "C" int open(const char* path, int flags, ...) {
  static OpenFn real_open = reinterpret_cast<OpenFn>(dlsym(RTLD_NEXT, "open"));
  mode_t mode = 0;
  if (flags & O_CREAT) {
    va_list ap;
    va_start(ap, flags);
    mode = static_cast<mode_t>(va_arg(ap, int));
    va_end(ap);
  }
  int fd = (flags & O_CREAT) ? real_open(path, flags, mode) : real_open(path, flags);
  if (!IsPcmPath(path) || (flags & (O_WRONLY | O_RDWR)) == 0) {
    return fd;
  }
  return CacheAndDup(path, fd);
}

extern "C" int open64(const char* path, int flags, ...) {
  static OpenFn real_open64 = reinterpret_cast<OpenFn>(dlsym(RTLD_NEXT, "open64"));
  mode_t mode = 0;
  if (flags & O_CREAT) {
    va_list ap;
    va_start(ap, flags);
    mode = static_cast<mode_t>(va_arg(ap, int));
    va_end(ap);
  }
  int fd = (flags & O_CREAT) ? real_open64(path, flags, mode) : real_open64(path, flags);
  if (!IsPcmPath(path) || (flags & (O_WRONLY | O_RDWR)) == 0) {
    return fd;
  }
  return CacheAndDup(path, fd);
}

extern "C" int openat(int dirfd, const char* path, int flags, ...) {
  static OpenatFn real_openat = reinterpret_cast<OpenatFn>(dlsym(RTLD_NEXT, "openat"));
  mode_t mode = 0;
  if (flags & O_CREAT) {
    va_list ap;
    va_start(ap, flags);
    mode = static_cast<mode_t>(va_arg(ap, int));
    va_end(ap);
  }
  int fd = (flags & O_CREAT) ? real_openat(dirfd, path, flags, mode)
                             : real_openat(dirfd, path, flags);
  if (!IsPcmPath(path) || (flags & (O_WRONLY | O_RDWR)) == 0) {
    return fd;
  }
  return CacheAndDup(path, fd);
}

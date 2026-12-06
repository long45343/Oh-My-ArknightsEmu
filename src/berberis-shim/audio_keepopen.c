// 音频 HAL 的“保持打开”垫片（LD_PRELOAD），纯 C，只依赖 libc。
//
// 为什么用纯 C：上一版用 C++ 写，默认链接了 libc++_shared.so，而那个 HAL 进程
// 的 linker namespace 里找不到它，库加载失败导致音频 HAL 起不来、系统半死。
// 现在只用 libc 的 dlsym/open/dup/close，NEEDED 只有 libc.so。
//
// 作用：HAL 每次播放都对 /dev/snd/pcm* 做 open → 写 → close。第一次打开时把真实
// fd 记住并返回 dup()；以后每次打开都返回同一个真实 fd 的副本。HAL 关掉的只是
// 副本，设备句柄一直开着，重开时不需要重新走驱动建流。
#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <stdarg.h>
#include <string.h>
#include <unistd.h>

#define MAX_PCM 8
#define PATH_MAX_LEN 96

static struct {
  char path[PATH_MAX_LEN];
  int fd;
} g_cache[MAX_PCM];
static int g_cache_count;
static int g_resolving;

static int is_pcm(const char *path) {
  return path != NULL && strncmp(path, "/dev/snd/pcm", 12) == 0;
}

static int cached_fd(const char *path) {
  for (int i = 0; i < g_cache_count; ++i) {
    if (strncmp(g_cache[i].path, path, PATH_MAX_LEN) == 0) {
      return g_cache[i].fd;
    }
  }
  return -1;
}

static int keep_and_dup(const char *path, int real_fd) {
  if (real_fd < 0) {
    return real_fd;
  }
  int fd = cached_fd(path);
  if (fd >= 0) {
    close(real_fd);  // 已经有一份真实句柄了
    return dup(fd);
  }
  if (g_cache_count < MAX_PCM && strlen(path) < PATH_MAX_LEN) {
    strncpy(g_cache[g_cache_count].path, path, PATH_MAX_LEN - 1);
    g_cache[g_cache_count].path[PATH_MAX_LEN - 1] = '\0';
    g_cache[g_cache_count].fd = real_fd;
    ++g_cache_count;
  }
  return dup(real_fd);
}

// 避免 dlsym 自身触发 open 造成递归
static int resolve_and_open(const char *sym, const char *path, int flags, mode_t mode,
                            int has_mode) {
  if (g_resolving) {
    return -1;
  }
  g_resolving = 1;
  int (*real_open)(const char *, int, ...) = (int (*)(const char *, int, ...))dlsym(RTLD_NEXT, sym);
  g_resolving = 0;
  if (real_open == NULL) {
    return -1;
  }
  int fd = has_mode ? real_open(path, flags, mode) : real_open(path, flags);
  if (!is_pcm(path) || (flags & (O_WRONLY | O_RDWR)) == 0) {
    return fd;
  }
  return keep_and_dup(path, fd);
}

int open(const char *path, int flags, ...) {
  mode_t mode = 0;
  int has_mode = 0;
  if (flags & O_CREAT) {
    va_list ap;
    va_start(ap, flags);
    mode = (mode_t)va_arg(ap, int);
    va_end(ap);
    has_mode = 1;
  }
  return resolve_and_open("open", path, flags, mode, has_mode);
}

int open64(const char *path, int flags, ...) {
  mode_t mode = 0;
  int has_mode = 0;
  if (flags & O_CREAT) {
    va_list ap;
    va_start(ap, flags);
    mode = (mode_t)va_arg(ap, int);
    va_end(ap);
    has_mode = 1;
  }
  return resolve_and_open("open64", path, flags, mode, has_mode);
}

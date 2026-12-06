/*
 * 最小 liblog 兼容层。
 *
 * 为什么需要：berberis 的源码走 AOSP 的 <cutils/log.h>，而 NDK 只提供
 * <android/log.h>（只有 __android_log_print/vprint）。这里补上 AOSP 里
 * ALOG* 与 android_printLog 的等价物，行为与 liblog 一致（可变参数 + LOG_TAG）。
 *
 * 只覆盖本工程实际用到的宏：ALOGV/D/I/W/E、LOG_PRI、android_printLog。
 */
#ifndef BERBERIS_SHIM_CUTILS_LOG_H_
#define BERBERIS_SHIM_CUTILS_LOG_H_

#include <android/log.h>

#include <cstdarg>
#include <cstdlib>

#ifndef LOG_TAG
#define LOG_TAG nullptr
#endif

static inline int android_printLog(int prio, const char* tag, const char* fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  int ret = __android_log_vprint(prio, tag, fmt, ap);
  va_end(ap);
  return ret;
}

#undef LOG_PRI
#define LOG_PRI(priority, tag, ...) android_printLog(priority, tag, __VA_ARGS__)

#define ALOGV(...) ((void)android_printLog(ANDROID_LOG_VERBOSE, LOG_TAG, __VA_ARGS__))
#define ALOGD(...) ((void)android_printLog(ANDROID_LOG_DEBUG, LOG_TAG, __VA_ARGS__))
#define ALOGI(...) ((void)android_printLog(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__))
#define ALOGW(...) ((void)android_printLog(ANDROID_LOG_WARN, LOG_TAG, __VA_ARGS__))
#define ALOGE(...) ((void)android_printLog(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__))
#define ALOGF(...) ((void)android_printLog(ANDROID_LOG_FATAL, LOG_TAG, __VA_ARGS__))

// AOSP 的断言式日志宏（berberis/base/checks.h 依赖）。
#define LOG_ALWAYS_FATAL_IF(cond, ...)                    \
  do {                                                    \
    if (cond) {                                           \
      android_printLog(ANDROID_LOG_FATAL, LOG_TAG, __VA_ARGS__); \
      abort();                                            \
    }                                                     \
  } while (0)
#define LOG_ALWAYS_FATAL(...)                             \
  do {                                                    \
    android_printLog(ANDROID_LOG_FATAL, LOG_TAG, __VA_ARGS__);   \
    abort();                                              \
  } while (0)
#define LOG_FATAL_IF(cond, ...) LOG_ALWAYS_FATAL_IF(cond, __VA_ARGS__)

#endif  // BERBERIS_SHIM_CUTILS_LOG_H_

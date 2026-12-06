// AOSP libbase 的最小等价实现。
//
// 为什么不用现成 libbase：翻译器只用到 8 个函数（链接器列出来的），而 libbase
// 整体会拖进它自己的 logging/abort 机制和一批头依赖。这里按 AOSP 语义实现，
// 行为与上游一致，但只保留必要部分。
//
// 覆盖：Basename / Dirname / StartsWith / EndsWith / Split /
//       StringAppendV / StringPrintf / ReadFileToString
#include <android-base/file.h>
#include <android-base/strings.h>
#include <android-base/stringprintf.h>

#include <fcntl.h>
#include <unistd.h>

#include <cerrno>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace android {
namespace base {

std::string Basename(const std::string_view& path) {
  size_t last_slash = path.rfind('/');
  if (last_slash == std::string_view::npos) {
    return std::string(path);
  }
  return std::string(path.substr(last_slash + 1));
}

std::string Dirname(const std::string_view& path) {
  size_t last_slash = path.rfind('/');
  if (last_slash == std::string_view::npos) {
    return ".";
  }
  if (last_slash == 0) {
    return "/";
  }
  return std::string(path.substr(0, last_slash));
}

bool StartsWith(const std::string_view& input, const std::string_view& prefix) {
  return input.substr(0, prefix.size()) == prefix;
}

bool EndsWith(const std::string_view& input, const std::string_view& suffix) {
  return input.size() >= suffix.size() &&
         input.substr(input.size() - suffix.size()) == suffix;
}

std::vector<std::string> Split(const std::string& s, const std::string& delimiters) {
  std::vector<std::string> result;
  size_t base = 0;
  while (true) {
    size_t found = s.find_first_of(delimiters, base);
    if (found == std::string::npos) {
      // 末尾有空串不加，符合 AOSP 行为
      if (base < s.size()) {
        result.push_back(s.substr(base));
      }
      return result;
    }
    if (found > base) {
      result.push_back(s.substr(base, found - base));
    }
    base = found + 1;
  }
}

void StringAppendV(std::string* dst, const char* format, va_list ap) {
  // 先按 192 字节试，不够再翻倍
  char space[192];
  va_list ap_copy;
  va_copy(ap_copy, ap);
  int result = vsnprintf(space, sizeof(space), format, ap_copy);
  va_end(ap_copy);

  if (result < 0) {
    return;
  }
  if (static_cast<size_t>(result) < sizeof(space)) {
    dst->append(space, static_cast<size_t>(result));
    return;
  }
  std::vector<char> big(static_cast<size_t>(result) + 1);
  va_copy(ap_copy, ap);
  int result2 = vsnprintf(big.data(), big.size(), format, ap_copy);
  va_end(ap_copy);
  if (result2 >= 0) {
    dst->append(big.data(), static_cast<size_t>(result2));
  }
}

std::string StringPrintf(const char* fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  std::string result;
  StringAppendV(&result, fmt, ap);
  va_end(ap);
  return result;
}

bool ReadFileToString(const std::string& path, std::string* content, bool /*follow_links*/) {
  content->clear();
  int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
  if (fd == -1) {
    return false;
  }
  char buf[4096];
  while (true) {
    ssize_t n = read(fd, buf, sizeof(buf));
    if (n == 0) {
      break;
    }
    if (n < 0) {
      if (errno == EINTR) {
        continue;
      }
      close(fd);
      return false;
    }
    content->append(buf, static_cast<size_t>(n));
  }
  close(fd);
  return true;
}

}  // namespace base
}  // namespace android

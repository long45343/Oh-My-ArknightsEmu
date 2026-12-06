// compiler-rt 的 private/CFIShadow.h 桩。
//
// 为什么需要：guest_loader.cc 只用到里面的 kLibraryAlignment（加载 guest
// 可执行文件时的 mmap 对齐）。该头来自 compiler-rt，NDK 不自带。
// 对齐取 4 KiB：本机宿主页就是 4 KiB，且它只是 mmap 对齐参数，取大不影响正确性。
#ifndef BERBERIS_SHIM_PRIVATE_CFISHADOW_H_
#define BERBERIS_SHIM_PRIVATE_CFISHADOW_H_

namespace __cfi {

enum { kLibraryAlignment = 1 << 12 };

}  // namespace __cfi

using __cfi::kLibraryAlignment;

#endif  // BERBERIS_SHIM_PRIVATE_CFISHADOW_H_

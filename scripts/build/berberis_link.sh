#!/bin/bash
# 在 WSL 里用 NDK clang 完成链接（编译在 Windows 侧用 LLVM 21 做）。
#
# 为什么拆开：LLVM 21 原生编译能避开 clang 19 的 ICE，但 Windows 版 LLVM 没有
# Android 的 crtbegin_so.o / libc++ 目标库 / libunwind；这些只有 NDK 有。
# 目标文件是普通 ELF，跨编译器链接没有额外风险。
#
# 产物：$REPO_ROOT/build/berberis/libberberis_arm64.so
set -eu
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
find_ndk() {
  for cand in "${BB_NDK:-}" "${ANDROID_NDK_HOME:-}" "${ANDROID_NDK_ROOT:-}"; do
    [ -z "$cand" ] && continue
    if [ -d "$cand/toolchains/llvm/prebuilt/linux-x86_64" ]; then
      echo "$cand/toolchains/llvm/prebuilt/linux-x86_64"; return 0
    elif [ -d "$cand/sysroot" ]; then
      echo "$cand"; return 0
    fi
  done
  for d in /opt/android-ndk* "$HOME"/android-ndk* /root/android-ndk*; do
    if [ -d "$d/toolchains/llvm/prebuilt/linux-x86_64" ]; then
      echo "$d/toolchains/llvm/prebuilt/linux-x86_64"; return 0
    fi
  done
  echo "[FATAL] Android NDK not found; set BB_NDK or ANDROID_NDK_HOME." >&2
  exit 1
}
R="$(find_ndk)"
NDK_CXX=$R/bin/clang++
SYS=$R/sysroot
TARGET=x86_64-linux-android35
OUT="${BERBERIS_OUT:-$REPO_ROOT/build/berberis}"
STUB=$OUT/stub
SHIM="${BERBERIS_SHIM:-$REPO_ROOT/src/berberis-shim}"

mkdir -p "$STUB"

# 1) libdl_android 链接期桩：SONAME 必须与目标一致，运行时由 guest 提供真身。
"$NDK_CXX" --target=$TARGET --sysroot="$SYS" -std=c++20 -O2 -fPIC -fno-exceptions -fno-rtti \
  -shared -o "$STUB/libdl_android.so" "$SHIM/dl_android_stub.cc" \
  -Wl,-soname,libdl_android.so

# 1b) libc++.so 桩：只提供 SONAME，符号运行时由 guest 的 /system/lib64/libc++.so 解析。
#     发布版的 NEEDED 里就是 libc++.so，这里保持一致。
echo 'extern "C" void berberis_libcpp_stub() {}' > "$STUB/libcxx_stub.cc"
"$NDK_CXX" --target=$TARGET --sysroot="$SYS" -std=c++20 -fPIC -fno-exceptions -fno-rtti \
  -shared -o "$STUB/libc++.so" "$STUB/libcxx_stub.cc" -Wl,-soname,libc++.so

# 2) 主库
objects=$(find "$OUT/obj" -name "*.o" | sort)
count=$(echo "$objects" | wc -l)
echo "链接 $count 个目标文件"
# shellcheck disable=SC2086
"$NDK_CXX" --target=$TARGET --sysroot="$SYS" \
  -shared -o "$OUT/libberberis_arm64.so" $objects \
  -Wl,-soname,libberberis_arm64.so \
  -Wl,--allow-shlib-undefined \
  -Wl,--exclude-libs,ALL \
  -L"$STUB" -l:libdl_android.so -l:libc++.so \
  -L"$SYS/usr/lib/$TARGET" \
  -llog -landroid -Wl,-Bstatic -lz -Wl,-Bdynamic -lm -ldl -lc

# 3) strip：发布版是 stripped 的，符号表占 4 MB 纯属白带
"$R/bin/llvm-strip" --strip-unneeded "$OUT/libberberis_arm64.so"

ls -l "$OUT/libberberis_arm64.so"

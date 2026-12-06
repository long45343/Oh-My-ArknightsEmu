#!/bin/bash
# 在 Windows 侧用 LLVM 21 + NDK r28 sysroot 构建 libberberis_arm64.so。
#
# 为什么不用 WSL 里的 NDK clang 19：它在 heavy_optimizer/arm64/frontend.cc 上
# 必然触发内部错误（模板实例化段错误），换优化级别/标准/异常开关都无效。
# 本机已有 LLVM 21（toolchain/llvm）与复制过来的 NDK sysroot
# （toolchain/ndk-sysroot），用它们原生编译既避开 ICE，也比 WSL 走 /mnt/e 快。
#
# 生成器仍走 WSL（纯 Python，需在 Linux 侧跑更稳），产出落在同一个 gen 目录。
#
# 用法：bash scripts/build/berberis_build_win.sh [gen|cc|all]
set -u
SUB=${1:-all}
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ROOT="$(cygpath -m "$REPO_ROOT" 2>/dev/null || printf '%s' "$REPO_ROOT")"
SRC=$ROOT/src/digitalis/binary_translation
OUT=$ROOT/build/berberis

export BB_CXX="$ROOT/toolchain/llvm/clang+llvm-21.1.0-x86_64-pc-windows-msvc/bin/clang++.exe"
export BB_SYSROOT="$ROOT/toolchain/ndk-sysroot"
export BERBERIS_SRC="$SRC"
export BERBERIS_AOSP="$ROOT/src/aosp-extra"
export BERBERIS_SHIM="$ROOT/src/berberis-shim"
export BERBERIS_OUT="$OUT"
# NDK sysroot 的包含顺序：C++ 标准库必须在 C 库之前（libc++ 会检查这一点）。
# libc++ 头用 NDK 自带的那套（已把 __config_site 的命名空间改成 __1），
# 这样与 guest 的 libc++.so 符号一致；顺序上 C++ 头必须先于 C 库头。
export BB_EXTRA_FLAGS="-isystem $BB_SYSROOT/usr/include/c++/v1 -isystem $BB_SYSROOT/usr/include/x86_64-linux-android -isystem $BB_SYSROOT/usr/include"

if [ "$SUB" = "gen" ] || [ "$SUB" = "all" ]; then
  MSYS_NO_PATHCONV=1 wsl -u root -- env \
    REPO_ROOT_WSL="$(wsl wslpath -u "$(cygpath -w "$REPO_ROOT")" 2>/dev/null || printf '%s' "$REPO_ROOT")"
    BERBERIS_SRC="$REPO_ROOT_WSL/src/digitalis/binary_translation" \
    BERBERIS_AOSP="$REPO_ROOT_WSL/src/aosp-extra" \
    BERBERIS_SHIM="$REPO_ROOT_WSL/src/berberis-shim" \
    BERBERIS_OUT="$REPO_ROOT_WSL/build/berberis" \
    python3 "$SCRIPT_DIR/berberis_build.py" gen || exit 1
fi

if [ "$SUB" = "cc" ] || [ "$SUB" = "all" ]; then
  python "$SCRIPT_DIR/berberis_build.py" cc || exit 1
  LINK_WIN="$(cygpath -w "$SCRIPT_DIR/berberis_link.sh")"
LINK_WSL="$(wsl wslpath -u "$LINK_WIN")"
MSYS_NO_PATHCONV=1 wsl -u root -- bash "$LINK_WSL"
fi

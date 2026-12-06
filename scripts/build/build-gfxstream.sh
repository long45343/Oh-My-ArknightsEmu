#!/usr/bin/env bash
# Configure and build gfxstream_backend.dll on Windows using clang-cl + Ninja.
# Usage: bash scripts/build/build-gfxstream.sh [-j N] [--reconfigure]
set -euo pipefail

# Prevent Git Bash MSYS from mangling /I and /std:c++20 passed to cmake.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL="*"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../env.sh
source "$SCRIPT_DIR/../env.sh"

JOBS="12"
RECONFIGURE="0"
for arg in "$@"; do
    case "$arg" in
        --reconfigure) RECONFIGURE="1" ;;
        -j*) JOBS="${arg#-j}"; [ -z "$JOBS" ] && JOBS="12" ;;
        [0-9]*) JOBS="$arg" ;;
    esac
done

CC_BIN="$(command -v clang-cl.exe || command -v clang-cl || true)"
LD_BIN="$(command -v lld-link.exe || command -v lld-link || true)"
AR_BIN="$(command -v llvm-lib.exe || command -v llvm-lib || true)"
RC_BIN="${WINSDK_RC_EXE:-$(command -v rc.exe || true)}"

for bin in "$CC_BIN" "$LD_BIN" "$AR_BIN" "$RC_BIN"; do
    if [ -z "$bin" ]; then
        echo "[FATAL] Required build tool missing (clang-cl / lld-link / llvm-lib / rc.exe)." >&2
        exit 1
    fi
done

CC_BIN="$(cygpath -m "$CC_BIN")"
LD_BIN="$(cygpath -m "$LD_BIN")"
AR_BIN="$(cygpath -m "$AR_BIN")"
RC_BIN="$(cygpath -m "$RC_BIN")"

SRC_DIR="$LONGANDROIDEMU_ROOT_WIN/src/aosp/hardware/google/gfxstream"
BUILD_DIR="$LONGANDROIDEMU_ROOT_WIN/build/gfxstream"
BUILD_POSIX="$LONGANDROIDEMU_ROOT/build/gfxstream"
AEMU_INC="$LONGANDROIDEMU_ROOT_WIN/src/aosp/hardware/google/aemu/windows/includes"
SUPP="-Wno-c++98-compat -Wno-c++98-compat-pedantic -Wno-padded -Wno-nonportable-system-include-path -Wno-reserved-macro-identifier"

# If cached compiler differs (e.g., stale cl.exe cache), delete cache upfront so CMake
# doesn't drop -DCMAKE_C_COMPILER on an automatic mid-configure reset.
if [ -f "$BUILD_POSIX/CMakeCache.txt" ] && ! grep -q "CMAKE_CXX_COMPILER:FILEPATH=$CC_BIN" "$BUILD_POSIX/CMakeCache.txt" 2>/dev/null; then
    RECONFIGURE="1"
fi

if [ "$RECONFIGURE" = "1" ] || [ ! -f "$BUILD_POSIX/CMakeCache.txt" ]; then
    rm -f "$BUILD_POSIX/CMakeCache.txt"
    rm -rf "$BUILD_POSIX/CMakeFiles"
    cmake -S "$SRC_DIR" -B "$BUILD_DIR" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER="$CC_BIN" \
        -DCMAKE_CXX_COMPILER="$CC_BIN" \
        -DCMAKE_LINKER="$LD_BIN" \
        -DCMAKE_AR="$AR_BIN" \
        -DCMAKE_RC_COMPILER="$RC_BIN" \
        -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreadedDLL \
        -DCMAKE_C_FLAGS="/I\"$AEMU_INC\"" \
        -DCMAKE_CXX_FLAGS="/std:c++20 /I\"$AEMU_INC\" $SUPP -DGFXSTREAM_UNSTABLE_VULKAN_EXTERNAL_SYNC=1"
fi

cmake --build "$BUILD_DIR" --target gfxstream_backend --config Release -j "$JOBS"

OUT_DLL="$LONGANDROIDEMU_ROOT/build/gfxstream/gfxstream_backend.dll"
REL_DIR="$LONGANDROIDEMU_ROOT/build/crosvm-target/release"
mkdir -p "$REL_DIR"
cp -f "$OUT_DLL" "$REL_DIR/gfxstream_backend.dll"
ls -lh "$OUT_DLL" "$REL_DIR/gfxstream_backend.dll"

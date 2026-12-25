#!/usr/bin/env bash
# Configure and build external_renderer_ipc.dll (MuMu12 ABI) and lae_shm_bench.exe.
# Usage: bash scripts/build/build-maa-ipc.sh [--reconfigure]
set -euo pipefail

export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL="*"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../env.sh
source "$SCRIPT_DIR/../env.sh"

RECONFIGURE="0"
for arg in "$@"; do
    case "$arg" in
        --reconfigure) RECONFIGURE="1" ;;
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

SRC_DIR="$LONGANDROIDEMU_ROOT_WIN/src/maa-ipc"
BUILD_DIR="$LONGANDROIDEMU_ROOT_WIN/build/maa-ipc"
BUILD_POSIX="$LONGANDROIDEMU_ROOT/build/maa-ipc"

if [ -f "$BUILD_POSIX/CMakeCache.txt" ] && ! grep -q "CMAKE_CXX_COMPILER:FILEPATH=$CC_BIN" "$BUILD_POSIX/CMakeCache.txt" 2>/dev/null; then
    RECONFIGURE="1"
fi

if [ "$RECONFIGURE" = "1" ] || [ ! -f "$BUILD_POSIX/CMakeCache.txt" ]; then
    rm -f "$BUILD_POSIX/CMakeCache.txt"
    rm -rf "$BUILD_POSIX/CMakeFiles"
    cmake -S "$SRC_DIR" -B "$BUILD_DIR" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_CXX_COMPILER="$CC_BIN" \
        -DCMAKE_LINKER="$LD_BIN" \
        -DCMAKE_AR="$AR_BIN" \
        -DCMAKE_RC_COMPILER="$RC_BIN" \
        -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded
fi

cmake --build "$BUILD_DIR" --config Release

OUT_DLL="$BUILD_POSIX/external_renderer_ipc.dll"
OUT_BENCH="$BUILD_POSIX/lae_shm_bench.exe"
OUT_EMBED="$BUILD_POSIX/lae_embed_test.exe"
OUT_MUMU_MGR="$BUILD_POSIX/MuMuManager.exe"
REL_DIR="$LONGANDROIDEMU_ROOT/build/crosvm-target/release"
SHELL_DIR="$REL_DIR/shell"
SDK_DIR="$SHELL_DIR/sdk"

mkdir -p "$SDK_DIR"
cp -f "$OUT_DLL" "$SDK_DIR/external_renderer_ipc.dll"
cp -f "$OUT_DLL" "$REL_DIR/external_renderer_ipc.dll"
cp -f "$OUT_MUMU_MGR" "$SHELL_DIR/MuMuManager.exe"
ls -lh "$OUT_DLL" "$OUT_BENCH" "$OUT_EMBED" "$SHELL_DIR/MuMuManager.exe" "$SDK_DIR/external_renderer_ipc.dll"

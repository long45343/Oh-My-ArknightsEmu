#!/usr/bin/env bash
# Build the Flutter Windows UI shell (ui/) using Ninja + MSVC cl.exe (bypassing
# MSBuild's UAP.props check on minimal Desktop-only Windows SDK installations).
# Usage: bash scripts/build/build-ui.sh [--reconfigure]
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

FLUTTER_BAT="${FLUTTER_BAT:-}"
if [ -z "$FLUTTER_BAT" ] && [ -n "${FLUTTER_ROOT:-}" ] && [ -f "$(cygpath -u "$FLUTTER_ROOT")/bin/flutter.bat" ]; then
    FLUTTER_BAT="$(cygpath -m "$(cygpath -u "$FLUTTER_ROOT")/bin/flutter.bat")"
elif [ -z "$FLUTTER_BAT" ] && command -v flutter.bat >/dev/null 2>&1; then
    FLUTTER_BAT="$(cygpath -m "$(command -v flutter.bat)")"
fi
if [ -z "$FLUTTER_BAT" ]; then
    echo "[FATAL] flutter.bat not found. Ensure Flutter is on PATH or set FLUTTER_ROOT / FLUTTER_BAT." >&2
    exit 1
fi

UI_DIR="$LONGANDROIDEMU_ROOT/ui"
UI_WIN="$LONGANDROIDEMU_ROOT_WIN/ui"
SRC_DIR="$UI_WIN/windows"
BUILD_DIR="$UI_WIN/build/windows/x64-ninja"
BUILD_POSIX="$UI_DIR/build/windows/x64-ninja"
INSTALL_DIR="$UI_WIN/build/windows/x64/runner/Release"
INSTALL_POSIX="$UI_DIR/build/windows/x64/runner/Release"

RC_BIN="${WINSDK_RC_EXE:-$(command -v rc.exe || true)}"
if [ -z "$RC_BIN" ]; then
    echo "[FATAL] rc.exe not found." >&2
    exit 1
fi
RC_BIN="$(cygpath -m "$RC_BIN")"

MT_BIN="$(dirname "$RC_BIN")/mt.exe"
if [ ! -f "$MT_BIN" ]; then
    MT_BIN="$(command -v mt.exe || true)"
fi
if [ -z "$MT_BIN" ]; then
    echo "[FATAL] mt.exe not found." >&2
    exit 1
fi
MT_BIN="$(cygpath -m "$MT_BIN")"

WINSDK_BIN_POSIX="$(cygpath -u "$(dirname "$RC_BIN")")"
export PATH="$WINSDK_BIN_POSIX:$PATH"
mkdir -p "$LONGANDROIDEMU_ROOT/tmp"
export TMP="$LONGANDROIDEMU_ROOT_WIN/tmp"
export TEMP="$LONGANDROIDEMU_ROOT_WIN/tmp"

CL_BIN="$(command -v cl.exe || true)"
if [ -z "$CL_BIN" ]; then
    echo "[FATAL] cl.exe not found. Ensure MSVC BuildTools is installed." >&2
    exit 1
fi
CL_BIN="$(cygpath -m "$CL_BIN")"

if [ ! -f "$UI_DIR/.dart_tool/package_config.json" ]; then
    echo "[INFO] Running flutter pub get..."
    (cd "$UI_DIR" && cmd.exe //C "$FLUTTER_BAT pub get")
fi

if [ ! -f "$UI_DIR/windows/flutter/ephemeral/generated_config.cmake" ]; then
    echo "[INFO] Generating Flutter Windows ephemeral config..."
    (cd "$UI_DIR" && cmd.exe //C "$FLUTTER_BAT build windows --config-only") || true
fi

mkdir -p "$UI_DIR/build/native_assets/windows"

if [ -f "$BUILD_POSIX/CMakeCache.txt" ] && ! grep -q "CMAKE_CXX_COMPILER:FILEPATH=$CL_BIN" "$BUILD_POSIX/CMakeCache.txt" 2>/dev/null; then
    RECONFIGURE="1"
fi

if [ "$RECONFIGURE" = "1" ] || [ ! -f "$BUILD_POSIX/CMakeCache.txt" ]; then
    rm -f "$BUILD_POSIX/CMakeCache.txt"
    rm -rf "$BUILD_POSIX/CMakeFiles"
    cmake -S "$SRC_DIR" -B "$BUILD_DIR" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_CXX_COMPILER="$CL_BIN" \
        -DCMAKE_RC_COMPILER="$RC_BIN" \
        -DCMAKE_MT="$MT_BIN" \
        -DCMAKE_INSTALL_PREFIX="$INSTALL_DIR"
fi

cmake --build "$BUILD_DIR" --target flutter_assemble
cmake --build "$BUILD_DIR"
cmake --install "$BUILD_DIR" --component Runtime

for req in \
    "$INSTALL_POSIX/lae_ui.exe" \
    "$INSTALL_POSIX/flutter_windows.dll" \
    "$INSTALL_POSIX/data/icudtl.dat" \
    "$INSTALL_POSIX/data/app.so" \
    "$INSTALL_POSIX/data/flutter_assets"; do
    if [ ! -e "$req" ]; then
        echo "[FATAL] Expected build output missing: $req" >&2
        exit 1
    fi
done

echo "[OK] Built Flutter Windows Release bundle at: $INSTALL_DIR/lae_ui.exe"

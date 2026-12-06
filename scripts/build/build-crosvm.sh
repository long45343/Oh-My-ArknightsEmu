#!/usr/bin/env bash
# Build crosvm.exe with all required Windows + WHPX + gfxstream features.
# Usage: bash scripts/build/build-crosvm.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../env.sh
source "$SCRIPT_DIR/../env.sh"

if ! command -v cargo >/dev/null 2>&1; then
    echo "[FATAL] cargo not found on PATH after sourcing scripts/env.sh" >&2
    exit 1
fi

FEATURES="android-sparse,audio,balloon,gpu,haxm,stats,pvclock,whpx,gfxstream,gfxstream_display,vulkan_display"

cd "$LONGANDROIDEMU_ROOT/src/crosvm"
echo "[build-crosvm] cargo build --release --features $FEATURES"
cargo build --release --features "$FEATURES"

OUT_EXE="$LONGANDROIDEMU_ROOT/build/crosvm-target/release/crosvm.exe"
GFX_DLL="$LONGANDROIDEMU_ROOT/build/gfxstream/gfxstream_backend.dll"
OUT_DIR="$(dirname "$OUT_EXE")"

if [ -f "$GFX_DLL" ]; then
    cp -f "$GFX_DLL" "$OUT_DIR/gfxstream_backend.dll"
fi

ls -lh "$OUT_EXE"
echo "[NOTE] Ensure runtime DLLs (gfxstream_backend.dll, libEGL.dll, libGLESv2.dll, d3dcompiler_47.dll, vulkan-1.dll, libslirp-0.dll) are present alongside crosvm.exe."

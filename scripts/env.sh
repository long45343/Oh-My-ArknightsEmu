#!/usr/bin/env bash
# LongAndroidEmu Windows (Git Bash) build environment setup.
# Usage: source scripts/env.sh

_lae_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export LONGANDROIDEMU_ROOT="$(cd "$_lae_script_dir/.." && pwd)"
export LONGANDROIDEMU_ROOT_WIN="$(cygpath -m "$LONGANDROIDEMU_ROOT" 2>/dev/null || printf '%s' "$LONGANDROIDEMU_ROOT")"

TOOLCHAIN_POSIX="${TOOLCHAIN_DIR:-$LONGANDROIDEMU_ROOT/toolchain}"
TOOLCHAIN_WIN="$(cygpath -m "$TOOLCHAIN_POSIX" 2>/dev/null || printf '%s' "$TOOLCHAIN_POSIX")"

# Rust / Cargo / build outputs (keep out of C:\ if repo lives on another drive)
[ -d "$TOOLCHAIN_POSIX/rustup" ] && export RUSTUP_HOME="${RUSTUP_HOME:-$TOOLCHAIN_WIN/rustup}"
[ -d "$TOOLCHAIN_POSIX/cargo" ] && export CARGO_HOME="${CARGO_HOME:-$TOOLCHAIN_WIN/cargo}"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$LONGANDROIDEMU_ROOT_WIN/build/crosvm-target}"

# Add portable toolchains if present under toolchain/, preserving system PATH fallback
_lae_prepend_path() {
    [ -d "$1" ] && export PATH="$1:$PATH"
}

_lae_cmake_dir="$(ls -d "$TOOLCHAIN_POSIX"/cmake-*/bin 2>/dev/null | sort -V | tail -n 1 || true)"
_lae_llvm_dir="$(ls -d "$TOOLCHAIN_POSIX"/llvm/clang+llvm-*/bin 2>/dev/null | sort -V | tail -n 1 || true)"

_lae_prepend_path "$TOOLCHAIN_POSIX/protoc/bin"
_lae_prepend_path "$TOOLCHAIN_POSIX/ninja"
[ -n "$_lae_cmake_dir" ] && _lae_prepend_path "$_lae_cmake_dir"
[ -n "$_lae_llvm_dir" ] && _lae_prepend_path "$_lae_llvm_dir"
_lae_prepend_path "$TOOLCHAIN_POSIX/cargo/bin"

if [ -x "$TOOLCHAIN_POSIX/protoc/bin/protoc.exe" ]; then
    export PROTOC="${PROTOC:-$TOOLCHAIN_POSIX/protoc/bin/protoc.exe}"
fi

# Discover MSVC & Windows 10/11 SDK automatically unless already supplied in env
if [ -z "${INCLUDE:-}" ] || [ -z "${LIB:-}" ]; then
    _vswhere="/c/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe"
    _vs_inst=""
    if [ -x "$_vswhere" ]; then
        _vs_inst="$("$_vswhere" -latest -products "*" -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>/dev/null | tr -d '\r' | head -n 1 || true)"
    fi
    if [ -n "$_vs_inst" ]; then
        _vs_posix="$(cygpath -u "$_vs_inst")"
        _msvc_ver="$(ls -1 "$_vs_posix/VC/Tools/MSVC" 2>/dev/null | sort -V | tail -n 1 || true)"
    else
        _msvc_ver=""
    fi

    _sdk_root="/c/Program Files (x86)/Windows Kits/10"
    _sdk_ver="$(ls -1 "$_sdk_root/Include" 2>/dev/null | grep -E '^[0-9]+\.' | sort -V | tail -n 1 || true)"

    if [ -n "$_msvc_ver" ] && [ -n "$_sdk_ver" ]; then
        _msvc_posix="$_vs_posix/VC/Tools/MSVC/$_msvc_ver"
        _msvc_win="$(cygpath -w "$_msvc_posix")"
        _sdk_win="$(cygpath -w "$_sdk_root")"
        _lae_prepend_path "$_msvc_posix/bin/Hostx64/x64"
        export INCLUDE="${INCLUDE:-$_msvc_win\\include;$_sdk_win\\Include\\$_sdk_ver\\ucrt;$_sdk_win\\Include\\$_sdk_ver\\shared;$_sdk_win\\Include\\$_sdk_ver\\um;$_sdk_win\\Include\\$_sdk_ver\\winrt}"
        export LIB="${LIB:-$_msvc_win\\lib\\x64;$_sdk_win\\Lib\\$_sdk_ver\\ucrt\\x64;$_sdk_win\\Lib\\$_sdk_ver\\um\\x64}"
        export WINSDK_RC_EXE="${WINSDK_RC_EXE:-$(cygpath -m "$_sdk_root/bin/$_sdk_ver/x64/rc.exe")}"
    else
        echo "[WARN] Could not auto-detect MSVC BuildTools or Windows 10/11 SDK." >&2
    fi
fi

# gfxstream host backend location (picked up by rutabaga_gfx build.rs)
export GFXSTREAM_PATH_RELEASE="${GFXSTREAM_PATH_RELEASE:-$LONGANDROIDEMU_ROOT_WIN/build/gfxstream/host}"
export GFXSTREAM_PATH="${GFXSTREAM_PATH:-$LONGANDROIDEMU_ROOT_WIN/build/gfxstream/host}"

unset _lae_script_dir _lae_cmake_dir _lae_llvm_dir _vswhere _vs_inst _vs_posix _msvc_ver _msvc_posix _msvc_win _sdk_root _sdk_ver _sdk_win

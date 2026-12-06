#!/usr/bin/env bash
# Fetch and pin DigitalisX64 + AOSP extra header repositories excluded from Git
# (they contain nested .git repositories and Linux symlinks that cannot be committed directly).
# Usage: bash scripts/build/fetch-berberis-deps.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

clone_pin() {
    local dst="$1" url="$2" rev="$3"
    if [ ! -d "$dst/.git" ]; then
        mkdir -p "$(dirname "$dst")"
        echo "[clone] $url -> $dst"
        git clone --filter=blob:none --no-checkout "$url" "$dst"
    else
        echo "[fetch] $dst"
        git -C "$dst" fetch --all --tags
    fi
    git -C "$dst" checkout --force "$rev"
}

echo "=== 1. DigitalisX64 repositories ==="
DIGI="$REPO_ROOT/src/digitalis"
clone_pin "$DIGI/binary_translation" "https://github.com/DigitalisX64/platform_frameworks_libs_binary_translation.git" "5d66dd11e23f7822c13ef7f8f50b64d01bdcaf5d"
clone_pin "$DIGI/digitalis_prebuilts" "https://github.com/DigitalisX64/digitalis_prebuilts.git" "631dc9b3fae1a55bff2aa9f67bc546a09c3365fc"
clone_pin "$DIGI/digitalis" "https://github.com/DigitalisX64/digitalis.git" "8c47635c96bc01bcef55924b695bf1de4abfa7c6"

for patch in 0016-digitalis-build-glue.diff 0018-digitalis-optimizations.diff; do
    PATCH_FILE="$REPO_ROOT/patches/$patch"
    if [ -f "$PATCH_FILE" ] && git -C "$DIGI/binary_translation" apply --check "$PATCH_FILE" 2>/dev/null; then
        echo "[apply] patches/$patch"
        git -C "$DIGI/binary_translation" apply "$PATCH_FILE"
    fi
done

echo "=== 2. AOSP extra header repositories ==="
AOSP_X="$REPO_ROOT/src/aosp-extra"
clone_pin "$AOSP_X/art" "https://android.googlesource.com/platform/art" "6484611fd45e69db9f33f98bfd6864014b030ecf"
clone_pin "$AOSP_X/bionic2" "https://android.googlesource.com/platform/bionic" "731631f300090436d7f5df80d50b6275c8c60a93"
clone_pin "$AOSP_X/googletest" "https://github.com/google/googletest" "29c6d63146d587e062217a5dfbbbaaedfab04f9e"
clone_pin "$AOSP_X/libbase" "https://android.googlesource.com/platform/system/libbase" "6d19b5c690fa4220c10e42c2326150bbd4d4b7bb"
clone_pin "$AOSP_X/libcxx" "https://android.googlesource.com/platform/external/libcxx" "4f4a65c06cecf421b56b9fea867d3aa7200f7f1a"
clone_pin "$AOSP_X/libprocinfo" "https://android.googlesource.com/platform/system/libprocinfo" "e8bf00215cb2175a87c38deb9ae3ff5a441ffd18"
clone_pin "$AOSP_X/libziparchive" "https://android.googlesource.com/platform/system/libziparchive" "2c0111226f2a666d416afb1ece6ff25906aea850"
clone_pin "$AOSP_X/lnh" "https://android.googlesource.com/platform/libnativehelper" "aef2939781fc0b57b4477df7160935cdf5697919"
clone_pin "$AOSP_X/native_bridge_support" "https://android.googlesource.com/platform/frameworks/libs/native_bridge_support" "b41bf84a958aad713dd7f1e3e0b9f39a03701b4d"

echo "=== 3. Stage bionic/include headers (copy instead of broken symlinks) ==="
mkdir -p "$AOSP_X/bionic/include"
rm -rf "$AOSP_X/bionic/include/platform" "$AOSP_X/bionic/include/private"
cp -rL "$AOSP_X/bionic2/libc/platform" "$AOSP_X/bionic/include/platform"
cp -rL "$AOSP_X/bionic2/libc/private"  "$AOSP_X/bionic/include/private"

echo "DONE: Digitalis and AOSP extra dependencies staged."

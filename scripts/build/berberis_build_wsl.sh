#!/bin/bash
# 在 WSL 内构建 libberberis_arm64.so。
#
# 为什么这么绕：源码在 /mnt/e（9p 文件系统），逐个文件编译慢一个数量级。
# 所以先把需要的源码同步到 WSL 本地盘 /tmp/bb，在本地盘编译，最后只把
# 产物 .so 与日志拷回 $REPO_ROOT/build/berberis（不落 C 盘做长期保存）。
#
# 用法（git-bash 里调用）：
#   MSYS_NO_PATHCONV=1 wsl -u root -- bash scripts/build/berberis_build_wsl.sh [plan|gen|cc|all]
set -u
SUB=${1:-all}
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC="$REPO_ROOT/src/digitalis/binary_translation"
DST="${BERBERIS_BUILD:-/tmp/bb}"

mkdir -p "$DST"

# 只同步构建需要的部分：翻译器源码（去掉 .git）与 AOSP 兼容头。
if [ "$SUB" != "cc" ] || [ ! -d "$DST/src" ]; then
  rm -rf "$DST/src.new"
  mkdir -p "$DST/src.new"
  tar -C "$SRC" --exclude=.git -cf - . 2>/dev/null | tar -C "$DST/src.new" -xf -
  mv "$DST/src.new" "$DST/src.$$" && rm -rf "$DST/src" && mv "$DST/src.$$" "$DST/src"
fi
if [ "$SUB" != "plan" ]; then
  for d in libbase libprocinfo native_bridge_support bionic lnh art; do
    mkdir -p "$DST/aosp/$d"
    tar -C "$REPO_ROOT/src/aosp-extra/$d" --exclude=.git -cf - . 2>/dev/null \
      | tar -C "$DST/aosp/$d" -xf - 2>/dev/null
  done
fi
rm -rf "$DST/shim"
mkdir -p "$DST/shim"
tar -C $REPO_ROOT/src/berberis-shim -cf - . | tar -C "$DST/shim" -xf -

export BERBERIS_BUILD=$DST
export BERBERIS_SRC=$DST/src
export BERBERIS_AOSP=$DST/aosp
export BERBERIS_SHIM=$DST/shim
export BERBERIS_OUT=$DST/out

python3 $SCRIPT_DIR/berberis_build.py "$SUB"
rc=$?

if [ -f "$DST/out/libberberis_arm64.so" ]; then
  mkdir -p $REPO_ROOT/build/berberis
  cp -f "$DST/out/libberberis_arm64.so" $REPO_ROOT/build/berberis/
  echo "已拷回 $REPO_ROOT/build/berberis/libberberis_arm64.so"
fi
exit $rc

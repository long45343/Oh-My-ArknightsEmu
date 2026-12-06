#!/usr/bin/env bash
# DigitalisX64 (Android 17) 本地快速开发/编译/测试/注入脚本
#
# 源码放在 Windows 侧方便直接编辑与入库：
#   src/digitalis/binary_translation
# 构建树放在 WSL 原生 ext4（默认 /tmp/digitalis-a17-build，可通过 DIGITALIS_BUILD_ROOT 覆盖）：
#   避免 9P 跨盘大量小文件编译过慢
#
# 用法（WSL root）：
#   wsl -u root -- bash scripts/build/digitalis-build.sh --init
#   wsl -u root -- bash scripts/build/digitalis-build.sh --fast [extra_targets...]
#   wsl -u root -- bash scripts/build/digitalis-build.sh --test
#   wsl -u root -- bash scripts/build/digitalis-build.sh --inject
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC_BT="$REPO_ROOT/src/digitalis/binary_translation"
SRC_PB="$REPO_ROOT/src/digitalis/digitalis_prebuilts"
BUILD_ROOT="${DIGITALIS_BUILD_ROOT:-/tmp/digitalis-a17-build}"
AOSP_TOP="$BUILD_ROOT/aosp"
FW_LIBS="$BUILD_ROOT/framework_libs"
GUEST_LIBS="$BUILD_ROOT/guest_libs"
ARTIFACT_OUT_DIR="${DIGITALIS_OUT_DIR:-$REPO_ROOT/build/digitalis}"

PRODUCT="digitalis_prebuilts"
PRODUCT_OUT="$AOSP_TOP/out/target/product/$PRODUCT"

IMG_A17="${IMG_A17:-$REPO_ROOT/guest/android17/cf-disk17.img}"
A17_WORK="${A17_WORK:-/tmp/digitalis-inject}"
SUPER_OFF=1048576
SYS_OFF=293601280
SYS_SZ=955084800

usage() {
  cat <<'EOF'
Usage: digitalis-build.sh <--init | --fast [targets...] | --test | --inject>
  --init    Pull reduced AOSP 17 tree & libs into $BUILD_ROOT and run full build
  --fast    Sync src/digitalis/binary_translation and incrementally rebuild libberberis_arm64
  --test    Sync src/digitalis/binary_translation, build & run Digitalis host unit tests
  --inject  Inject local_out/libberberis_arm64.so into cf-disk17.img system_a (crosvm must be stopped)
EOF
}

check_tools() {
  local missing=0
  for t in git python3 rsync curl unzip mkfs.erofs dd; do
    if ! command -v "$t" >/dev/null 2>&1; then
      echo "[MISSING] $t" >&2
      missing=$((missing + 1))
    fi
  done
  [ "$missing" -eq 0 ] || exit 1
}

sync_bt() {
  [ -d "$AOSP_TOP/frameworks/libs/binary_translation" ] || {
    echo "[FATAL] $AOSP_TOP 未初始化，请先运行 --init" >&2
    exit 1
  }
  echo "[sync] $SRC_BT -> $AOSP_TOP/frameworks/libs/binary_translation"
  rsync -a --delete --exclude='.git' "$SRC_BT/" "$AOSP_TOP/frameworks/libs/binary_translation/"
}

export_soong_env() {
  export ALLOW_MISSING_DEPENDENCIES=true
  export TARGET_BUILD_UNBUNDLED=true
  export SOONG_ONLY=true
  export SOONG_NINJA=ninja
  export SKIP_ABI_CHECKS=true
  export UNSAFE_DISABLE_HIDDENAPI_FLAGS=true
  export DISABLE_ARTIFACT_PATH_REQUIREMENTS=true
  export BUILD_USERNAME="${BUILD_USERNAME:-digitalis-local}"
  export BUILD_HOSTNAME="${BUILD_HOSTNAME:-longandroidemu}"
}

copy_artifacts() {
  mkdir -p "$ARTIFACT_OUT_DIR"
  local sys_lib="$PRODUCT_OUT/system/lib64"
  [ -f "$sys_lib/libberberis_arm64.so" ] || {
    echo "[FATAL] 未找到构建产物 $sys_lib/libberberis_arm64.so" >&2
    exit 1
  }
  cp -f "$sys_lib/libberberis_arm64.so" "$ARTIFACT_OUT_DIR/"
  cp -f "$sys_lib"/libberberis_proxy_*.so "$ARTIFACT_OUT_DIR/" 2>/dev/null || true
  if [ -f "$sys_lib/libberberis_exec_region.so" ]; then
    cp -f "$sys_lib/libberberis_exec_region.so" "$ARTIFACT_OUT_DIR/"
  fi
  ls -lh "$ARTIFACT_OUT_DIR/libberberis_arm64.so"
}

cmd_init() {
  check_tools
  mkdir -p "$BUILD_ROOT/tmp" "$FW_LIBS" "$GUEST_LIBS"
  echo "[1/4] 下载并提取 AOSP 17 依赖库 (fetch_aosp_libs.py)"
  python3 "$SRC_PB/scripts/fetch_aosp_libs.py" \
    --android android17 \
    --framework-out "$FW_LIBS" \
    --guest-out "$GUEST_LIBS" \
    --work-dir "$BUILD_ROOT/tmp"

  echo "[2/4] 拉取精简 AOSP 17 + Digitalis 源码树 (fetch_source.py)"
  python3 "$SRC_PB/scripts/fetch_source.py" \
    --android android17 \
    --top "$AOSP_TOP" \
    --jobs 8

  echo "[3/4] 同步本地 binary_translation 源码"
  sync_bt

  echo "[4/4] 执行 Unbundled Soong 构建 (build.sh)"
  bash "$SRC_PB/scripts/build.sh" "$AOSP_TOP" "$FW_LIBS"
  copy_artifacts
  echo "INIT_BUILD_DONE -> $ARTIFACT_OUT_DIR"
}

cmd_fast() {
  check_tools
  sync_bt
  export_soong_env
  cd "$AOSP_TOP"
  set +u
  # shellcheck disable=SC1091
  source build/envsetup.sh
  lunch "${PRODUCT}-trunk_staging-userdebug"
  set -u
  local targets=(libberberis_arm64)
  if [ "$#" -gt 0 ]; then
    targets=("$@")
  fi
  echo "[fast] m -j$(nproc) ${targets[*]}"
  m -j"$(nproc)" "${targets[@]}"
  copy_artifacts
  echo "FAST_BUILD_DONE -> $ARTIFACT_OUT_DIR"
}

cmd_test() {
  check_tools
  sync_bt
  export_soong_env
  cd "$AOSP_TOP"
  set +u
  # shellcheck disable=SC1091
  source build/envsetup.sh
  lunch "${PRODUCT}-trunk_staging-userdebug"
  set -u
  echo "[test] 编译 host tests..."
  m -j"$(nproc)" berberis_arm64_host_tests berberis_native_bridge_load_error_tests
  mkdir -p "$BUILD_ROOT/test-reports"
  bash "$SRC_PB/scripts/run-host-tests.sh" "$AOSP_TOP" "$BUILD_ROOT/test-reports"
}

cmd_inject() {
  check_tools
  if tasklist.exe 2>/dev/null | grep -qi "crosvm.exe"; then
    echo "[FATAL] crosvm.exe 正在运行，请先优雅关机：adb -s 127.0.0.1:6520 shell setprop sys.powerctl shutdown" >&2
    exit 1
  fi
  [ -f "$ARTIFACT_OUT_DIR/libberberis_arm64.so" ] || {
    echo "[FATAL] 缺少 $ARTIFACT_OUT_DIR/libberberis_arm64.so，请先运行 --init 或 --fast" >&2
    exit 1
  }
  [ -f "$IMG_A17" ] || { echo "[FATAL] 缺少 $IMG_A17" >&2; exit 1; }
  [ -d "$A17_WORK/system/system" ] || {
    echo "[FATAL] 缺少解包树 $A17_WORK/system/system" >&2
    exit 1
  }

  local sys_root="$A17_WORK/system/system"
  local fc="$sys_root/etc/selinux/plat_file_contexts"
  [ -f "$fc" ] || { echo "[FATAL] 找不到 $fc" >&2; exit 1; }

  echo "[inject] 覆盖 libberberis_arm64.so（及新增代理库）"
  cp -f "$ARTIFACT_OUT_DIR/libberberis_arm64.so" "$sys_root/lib64/libberberis_arm64.so"
  chmod 0644 "$sys_root/lib64/libberberis_arm64.so"
  if ls "$ARTIFACT_OUT_DIR"/libberberis_proxy_*.so >/dev/null 2>&1; then
    cp -f "$ARTIFACT_OUT_DIR"/libberberis_proxy_*.so "$sys_root/lib64/"
  fi
  if [ -f "$ARTIFACT_OUT_DIR/libberberis_exec_region.so" ]; then
    cp -f "$ARTIFACT_OUT_DIR/libberberis_exec_region.so" "$sys_root/lib64/"
  fi

  echo "[inject] 重建 system_new.erofs..."
  mkfs.erofs -zlz4 --file-contexts="$fc" "$A17_WORK/system_new.erofs" "$A17_WORK/system" >/dev/null
  local size
  size=$(stat -c %s "$A17_WORK/system_new.erofs")
  echo "  新 system_a=$size B / 上限=$SYS_SZ B"
  [ "$size" -le "$SYS_SZ" ] || { echo "[FATAL] system_a 超过分区上限" >&2; exit 1; }

  local abs=$((SUPER_OFF + SYS_OFF))
  echo "[inject] 写回 $IMG_A17 (offset=$abs)..."
  dd if="$A17_WORK/system_new.erofs" of="$IMG_A17" bs=1048576 seek=$((abs / 1048576)) conv=notrunc,fsync status=none
  echo "INJECT_DONE"
}

case "${1:-}" in
  --init)   shift; cmd_init "$@" ;;
  --fast)   shift; cmd_fast "$@" ;;
  --test)   shift; cmd_test "$@" ;;
  --inject) shift; cmd_inject "$@" ;;
  *) usage; exit 2 ;;
esac

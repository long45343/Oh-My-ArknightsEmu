#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC_IMG="${1:-$REPO_ROOT/guest/android17/vendor17.img}"
PATCH_TMP="$(mktemp -d /tmp/a17-patch.XXXXXX)"
WORK_DIR="$PATCH_TMP/work"
TMP_DIR="$PATCH_TMP/build"
SRC_MNT="$PATCH_TMP/src_mnt"
CHK_MNT="$PATCH_TMP/chk_mnt"
OUT_IMG="$PATCH_TMP/out.img"

cleanup() {
    cd / || true
    umount "$CHK_MNT" 2>/dev/null || true
    umount "$SRC_MNT" 2>/dev/null || true
    rm -rf "$PATCH_TMP" 2>/dev/null || true
}
trap cleanup EXIT

mkdir -p "$SRC_MNT" "$CHK_MNT" "$TMP_DIR"
umount "$CHK_MNT" 2>/dev/null || true
umount "$SRC_MNT" 2>/dev/null || true

mount -t erofs -o ro,loop "$SRC_IMG" "$SRC_MNT"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"
cp -a "$SRC_MNT/." "$WORK_DIR/"

SO="$WORK_DIR/lib64/libGLESv2_enc.so"
python3 - "$SO" <<'PY'
import sys

p = sys.argv[1]
off = 0xa443a
orig = bytes.fromhex(
    "80bb130e0000017515488b83480d0000498b5718498b4f20"
    "458b4710eb19458b471041f6c0027426488b83c806000049"
    "8b5718498b4f20"
)
patch = bytes.fromhex(
    "458b471041f6c002744441f6c010753e498b5718498b4f20"
    "80bb130e0000017509488b83480d0000eb0d488b83c80600"
    "00909090909090"
)
assert len(orig) == 55 and len(patch) == 55

with open(p, "r+b") as f:
    f.seek(off)
    cur = f.read(55)
    if cur != orig:
        raise SystemExit(f"Mismatch at 0x{off:x}: got {cur.hex()}")
    f.seek(off)
    f.write(patch)
print(f"Patched {p} at 0x{off:x} (55 bytes)")
PY

echo "=== Disassembly check ==="
objdump -d --start-address=0xa4436 --stop-address=0xa449d "$SO"

echo "=== Copy SELinux labels ==="
python3 $SCRIPT_DIR/copy_labels.py "$SRC_MNT" "$WORK_DIR" /vendor

echo "=== Repack EROFS ==="
rm -f "$OUT_IMG"
mkfs.erofs -zlz4 -U 8976B859-EC4F-6E49-AAA6-E8261CC30BDD --mount-point=/vendor "$OUT_IMG" "$WORK_DIR" >/dev/null

echo "=== Verify xattrs ==="
mount -t erofs -o ro,loop "$OUT_IMG" "$CHK_MNT"
SRC_XATTR=$(getfattr -d -m - "$SRC_MNT/lib64/libGLESv2_enc.so" 2>/dev/null || true)
CHK_XATTR=$(getfattr -d -m - "$CHK_MNT/lib64/libGLESv2_enc.so" 2>/dev/null || true)
echo "SRC: $SRC_XATTR"
echo "CHK: $CHK_XATTR"
if ! echo "$CHK_XATTR" | grep -q "security.selinux="; then
    echo "ERROR: missing security.selinux on patched libGLESv2_enc.so" >&2
    exit 1
fi

cd /
umount "$CHK_MNT"
umount "$SRC_MNT"

cp -f "$OUT_IMG" "$SRC_IMG"
ls -la "$SRC_IMG"
echo "SUCCESS"

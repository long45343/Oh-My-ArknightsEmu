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

SO_SYS="$WORK_DIR/lib64/libOpenglSystemCommon.so"
SO_ENC="$WORK_DIR/lib64/libGLESv2_enc.so"

python3 - "$SO_SYS" "$SO_ENC" <<'PY'
import sys

sys_path, enc_path = sys.argv[1:3]

with open(sys_path, "r+b") as f:
    data = bytearray(f.read())
    assert len(data) == 924624, f"Unexpected libOpenglSystemCommon.so size: {len(data)}"
    off = 0xdbda6
    orig = bytes.fromhex("4881fa00000100")  # cmp $0x10000, %rdx
    patch = bytes.fromhex("4881fa00f00700") # cmp $0x7f000, %rdx (508 KiB)
    cur = bytes(data[off:off+7])
    if cur != orig:
        raise SystemExit(f"Mismatch at 0x{off:x}: got {cur.hex()}")
    data[off:off+7] = patch
    f.seek(0)
    f.write(data)
    f.truncate()
print(f"Patched {sys_path} at 0x{off:x}: 0x10000 -> 0x7f000 (508 KiB)")

with open(enc_path, "rb") as f:
    enc = f.read()
if enc[0xb5d41:0xb5d4a] != bytes.fromhex("4989d64189f74889df"):
    raise SystemExit("ERROR: libGLESv2_enc.so missing s_glGenBuffers pool hook")
print("Verified libGLESv2_enc.so s_glGenBuffers pool hook intact")
PY

echo "=== Disassembly check (0xdbd90..0xdbdc0) ==="
python3 - "$WORK_DIR" "$TMP_DIR" <<'PY'
import sys
with open(sys.argv[1] + "/lib64/libOpenglSystemCommon.so", "rb") as f:
    b = f.read()
with open(sys.argv[2] + "/t1_slice.bin", "wb") as out:
    out.write(b[0xdbd90:0xdbdc0])
PY
objdump -D -b binary -m i386:x86-64 --adjust-vma=0xdbd90 "$TMP_DIR/t1_slice.bin"

echo "=== Copy SELinux labels & repack EROFS ==="
python3 $SCRIPT_DIR/copy_labels.py "$SRC_MNT" "$WORK_DIR" /vendor

rm -f "$OUT_IMG"
mkfs.erofs -zlz4 -U 8976B859-EC4F-6E49-AAA6-E8261CC30BDD --mount-point=/vendor "$OUT_IMG" "$WORK_DIR" >/dev/null

echo "=== Verify xattrs ==="
mount -t erofs -o ro,loop "$OUT_IMG" "$CHK_MNT"
for rel in lib64/libOpenglSystemCommon.so lib64/libGLESv2_enc.so; do
    CHK_XATTR=$(getfattr -d -m - "$CHK_MNT/$rel" 2>/dev/null || true)
    echo "CHK $rel: $CHK_XATTR"
    if ! echo "$CHK_XATTR" | grep -q "same_process_hal_file"; then
        echo "ERROR: missing same_process_hal_file xattr on $rel" >&2
        exit 1
    fi
done

cd /
umount "$CHK_MNT"
umount "$SRC_MNT"

cp -f "$OUT_IMG" "$SRC_IMG"
ls -la "$SRC_IMG"
echo "SUCCESS"

#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC_IMG="${1:-$REPO_ROOT/guest/android17/vendor17.img}"
NEW_SO="${2:-$REPO_ROOT/build/berberis/libberberis_arm64.so}"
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
cleanup

echo "=== 1. Mount current vendor17.img and copy to work dir ==="
mount -t erofs -o ro,loop "$SRC_IMG" "$SRC_MNT"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"
cp -a "$SRC_MNT/." "$WORK_DIR/"

echo "=== 2. Install libberberis_arm64_override.so + zzberberis.rc ==="
cp -f "$NEW_SO" "$WORK_DIR/lib64/libberberis_arm64_override.so"
chmod 0644 "$WORK_DIR/lib64/libberberis_arm64_override.so"
chown 0:0 "$WORK_DIR/lib64/libberberis_arm64_override.so"

cat > "$WORK_DIR/etc/init/zzberberis.rc" <<'RC'
on post-fs
    exec u:r:vendor_init:s0 -- /system/bin/mount -o bind /vendor/lib64/libberberis_arm64_override.so /system/lib64/libberberis_arm64.so
RC
chmod 0644 "$WORK_DIR/etc/init/zzberberis.rc"
chown 0:0 "$WORK_DIR/etc/init/zzberberis.rc"

echo "=== 3. Copy SELinux labels & set xattrs on new files ==="
python3 $SCRIPT_DIR/copy_labels.py "$SRC_MNT" "$WORK_DIR" /vendor
setfattr -n security.selinux -v "u:object_r:system_lib_file:s0" "$WORK_DIR/lib64/libberberis_arm64_override.so"
setfattr -n security.selinux -v "u:object_r:vendor_configs_file:s0" "$WORK_DIR/etc/init/zzberberis.rc"

echo "=== 4. Repack EROFS ==="
rm -f "$OUT_IMG"
mkfs.erofs -zlz4 -U 8976B859-EC4F-6E49-AAA6-E8261CC30BDD --mount-point=/vendor "$OUT_IMG" "$WORK_DIR" >/dev/null

echo "=== 5. Verify packed image xattrs & sizes ==="
mount -t erofs -o ro,loop "$OUT_IMG" "$CHK_MNT"
for rel in lib64/libGLESv2_enc.so lib64/libOpenglSystemCommon.so; do
    CHK_XATTR=$(getfattr -d -m - "$CHK_MNT/$rel" 2>/dev/null || true)
    echo "CHK $rel: $CHK_XATTR"
    if ! echo "$CHK_XATTR" | grep -q "same_process_hal_file"; then
        echo "ERROR: missing same_process_hal_file xattr on $rel" >&2
        exit 1
    fi
done
OVR_XATTR=$(getfattr -d -m - "$CHK_MNT/lib64/libberberis_arm64_override.so" 2>/dev/null || true)
RC_XATTR=$(getfattr -d -m - "$CHK_MNT/etc/init/zzberberis.rc" 2>/dev/null || true)
echo "CHK libberberis_arm64_override.so: $OVR_XATTR"
echo "CHK zzberberis.rc: $RC_XATTR"
echo "$OVR_XATTR" | grep -q "system_lib_file"
echo "$RC_XATTR" | grep -q "vendor_configs_file"

SRC_SZ=$(stat -c%s "$NEW_SO")
CHK_SZ=$(stat -c%s "$CHK_MNT/lib64/libberberis_arm64_override.so")
echo "Size check: src=$SRC_SZ chk=$CHK_SZ"
[ "$SRC_SZ" = "$CHK_SZ" ]

cd /
umount "$CHK_MNT"
umount "$SRC_MNT"

cp -f "$OUT_IMG" "$SRC_IMG"
ls -la "$SRC_IMG"
echo "SUCCESS"

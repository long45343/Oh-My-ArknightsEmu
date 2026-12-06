#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BASE="${1:-${GUEST_DIR:-$REPO_ROOT/guest/crdroid13}}"
EXT=$BASE/extracted
UNP=$BASE/unpack
DISK=$BASE/crdroid13-disk.img
VENDOR_OUT=$BASE/vendor_crdroid13.img
INITRD_OUT=$UNP/initrd_crdroid13.cpio

DEPLOY_TMP="$(mktemp -d /tmp/cr13-deploy.XXXXXX)"
WORK_V="$DEPLOY_TMP/v_work"
WORK_F="$DEPLOY_TMP/fs_work"
SRC_MNT="$DEPLOY_TMP/v_src"
CHK_MNT="$DEPLOY_TMP/v_chk"

cleanup() {
    cd / || true
    umount "$CHK_MNT" 2>/dev/null || true
  rm -rf "$DEPLOY_TMP" 2>/dev/null || true
    umount "$SRC_MNT" 2>/dev/null || true
}
trap cleanup EXIT

mkdir -p "$SRC_MNT" "$CHK_MNT" "$WORK_F"
cleanup

echo "=== 1. Patch fstab.cf.f2fs.cts in initrd_crdroid13.cpio ==="
rm -rf "$WORK_F" && mkdir -p "$WORK_F" && cd "$WORK_F"
cpio -id --quiet "first_stage_ramdisk/system/etc/fstab.cf.f2fs.cts" < "$UNP/raw_initrd.cpio" 2>/dev/null || true
python3 $SCRIPT_DIR/fstab_transform.py \
    "$WORK_F/first_stage_ramdisk/system/etc/fstab.cf.f2fs.cts" \
    "$WORK_F/fstab_new.txt"
python3 $SCRIPT_DIR/cpio_patch.py \
    "$UNP/raw_initrd.cpio" \
    "$INITRD_OUT" \
    "first_stage_ramdisk/system/etc/fstab.cf.f2fs.cts" \
    "$WORK_F/fstab_new.txt"
echo "--- Patched fstab key lines ---"
grep -E "^/dev/block/vdb|^system |^vendor " "$WORK_F/fstab_new.txt" | head -n 6
cd /

echo "=== 2. Customize vendor.img -> vendor_crdroid13.img ==="
mount -t erofs -o ro,loop "$EXT/vendor.img" "$SRC_MNT"
rm -rf "$WORK_V" && mkdir -p "$WORK_V"
cp -a "$SRC_MNT/." "$WORK_V/"

# Prevent eth0 rename
grep -q "disable_rename_eth0" "$WORK_V/build.prop" || printf '\nro.vendor.disable_rename_eth0=1\n' >> "$WORK_V/build.prop"

# Add zzdiag.sh + zzdiag.rc (network keepalive, adb key, screen unlock & boot diag to kmsg)
cat > "$WORK_V/bin/zzdiag.sh" <<'SH'
#!/system/bin/sh
klog() { echo "zzdiag: $*" > /dev/kmsg; }
i=0
while [ "$i" -lt 90 ]; do [ -e /sys/class/net/eth0 ] && break; sleep 1; i=$((i + 1)); done
klog "eth0 wait loops=$i"
fix_net() {
    /system/bin/ip link set eth0 up 2>/dev/null
    /system/bin/ip addr show dev eth0 | grep -q "10.0.2.4/" || /system/bin/ip addr add 10.0.2.4/24 dev eth0 2>/dev/null
    /system/bin/ip rule show | grep -q "1000:" || /system/bin/ip rule add pref 1000 from all lookup main 2>/dev/null
    /system/bin/ip route show | grep -q "default via 10.0.2.2" || /system/bin/ip route add default via 10.0.2.2 dev eth0 2>/dev/null
}
fix_net
mkdir -p /data/misc/adb
printf '%s\n' 'ADBKEY_PLACEHOLDER' > /data/misc/adb/adb_keys
chmod 0640 /data/misc/adb/adb_keys
chown system:shell /data/misc/adb/adb_keys 2>/dev/null
setprop service.adb.tcp.port 5555
setprop ctl.restart adbd
sleep 3
klog "adb port=$(getprop service.adb.tcp.port) adbd=$(getprop init.svc.adbd) ip=$(/system/bin/ip -4 addr show dev eth0 | tr '\n' ' ')"

/system/bin/settings put secure lockscreen.disabled 1 2>/dev/null
/system/bin/locksettings set-disabled true 2>/dev/null
/system/bin/svc power stayon true 2>/dev/null
/system/bin/settings put system screen_off_timeout 1800000 2>/dev/null
/system/bin/wm dismiss-keyguard 2>/dev/null
while true; do
    fix_net
    sleep 15
done
SH

python3 - "$WORK_V/bin/zzdiag.sh" <<'PY'
import glob, os, sys
p = sys.argv[1]
cands = []
if os.environ.get('ADB_PUBKEY'):
    cands.append(os.environ['ADB_PUBKEY'])
cands.append(os.path.expanduser('~/.android/adbkey.pub'))
cands.extend(sorted(glob.glob('/mnt/c/Users/*/.android/adbkey.pub')))
kf = next((c for c in cands if c and os.path.isfile(c)), None)
s = open(p, encoding='utf-8').read()
if kf:
    key = open(kf, encoding='utf-8').read().strip()
    s = s.replace('ADBKEY_PLACEHOLDER', key)
else:
    print('[INFO] No ADB_PUBKEY found; skipping /data/misc/adb/adb_keys injection')
    lines = [l for l in s.splitlines(True) if 'adb_keys' not in l and 'ADBKEY_PLACEHOLDER' not in l]
    s = ''.join(lines)
open(p, 'w', encoding='utf-8', newline='\n').write(s)
PY
chmod 0755 "$WORK_V/bin/zzdiag.sh"
chown 0:2000 "$WORK_V/bin/zzdiag.sh"

cat > "$WORK_V/etc/init/zzdiag.rc" <<'RC'
service zzdiag /vendor/bin/zzdiag.sh
    class core
    user root
    group root net_admin net_raw inet system log
    seclabel u:r:vendor_init:s0
RC
chmod 0644 "$WORK_V/etc/init/zzdiag.rc"
chown 0:0 "$WORK_V/etc/init/zzdiag.rc"

# Disable host-dependent CF APEXes not present in crosvm
for a in com.google.cf.light.apex com.google.cf.oemlock.apex com.google.cf.bt.apex com.google.cf.rild.apex com.android.hardware.uwb.apex com.android.hardware.threadnetwork.apex; do
    if [ -e "$WORK_V/apex/$a" ]; then
        mv "$WORK_V/apex/$a" "$WORK_V/apex/$a.off"
        echo "disabled $a"
    fi
done

# Disable seriallogging (/dev/hvc2 absent in crosvm)
mkdir -p "$WORK_V/etc/init-disabled"
if [ -f "$WORK_V/etc/init/seriallogging.rc" ]; then
    mv "$WORK_V/etc/init/seriallogging.rc" "$WORK_V/etc/init-disabled/seriallogging.rc"
    echo "disabled seriallogging.rc"
fi

# Empty sensors sub-HAL list: Cuttlefish sub-HAL crashes trying to connect to missing host control socket
if [ -f "$WORK_V/etc/sensors/hals.conf" ]; then
    printf '# Empty sub-HAL list for crosvm (cuttlefish sub-HAL depends on host socket)\n' > "$WORK_V/etc/sensors/hals.conf"
    echo "emptied etc/sensors/hals.conf"
fi

# Strip missing bluetooth_with_le_audio_policy_configuration_7_0.xml? No: com.android.hardware.audio.apex
# VINTF manifest requires IModule/bluetooth; install the policy XML cleanly so audio-hal registers all 3 modules.
if [ ! -f "$WORK_V/etc/bluetooth_with_le_audio_policy_configuration_7_0.xml" ] && [ -f "$BASE/bluetooth_with_le_audio_policy_configuration_7_0.xml" ]; then
    cp -f "$BASE/bluetooth_with_le_audio_policy_configuration_7_0.xml" "$WORK_V/etc/bluetooth_with_le_audio_policy_configuration_7_0.xml"
    chmod 0644 "$WORK_V/etc/bluetooth_with_le_audio_policy_configuration_7_0.xml"
    chown 0:0 "$WORK_V/etc/bluetooth_with_le_audio_policy_configuration_7_0.xml"
    echo "installed etc/bluetooth_with_le_audio_policy_configuration_7_0.xml"
fi

# Preserve original SELinux labels & set xattrs on new files
python3 $SCRIPT_DIR/copy_labels.py "$SRC_MNT" "$WORK_V" /vendo
setfattr -n security.selinux -v "u:object_r:vendor_file:s0" "$WORK_V/bin/zzdiag.sh"
setfattr -n security.selinux -v "u:object_r:vendor_configs_file:s0" "$WORK_V/etc/init/zzdiag.rc"
setfattr -n security.selinux -v "u:object_r:vendor_configs_file:s0" "$WORK_V/etc/init-disabled"
setfattr -n security.selinux -v "u:object_r:vendor_configs_file:s0" "$WORK_V/etc/init-disabled/seriallogging.rc" 2>/dev/null || true
if [ -f "$WORK_V/etc/bluetooth_with_le_audio_policy_configuration_7_0.xml" ]; then
    setfattr -n security.selinux -v "u:object_r:vendor_configs_file:s0" "$WORK_V/etc/bluetooth_with_le_audio_policy_configuration_7_0.xml"
fi

rm -f "$VENDOR_OUT"
mkfs.erofs -zlz4 -U 8976B859-EC4F-6E49-AAA6-E8261CC30BDD --mount-point=/vendor "$VENDOR_OUT" "$WORK_V" >/dev/null

echo "=== 3. Verify repacked vendor_crdroid13.img xattrs ==="
mount -t erofs -o ro,loop "$VENDOR_OUT" "$CHK_MNT"
for rel in lib64/libGLESv2_enc.so lib64/libOpenglSystemCommon.so; do
    CHK_XATTR=$(getfattr -d -m - "$CHK_MNT/$rel" 2>/dev/null || true)
    echo "CHK $rel: $CHK_XATTR"
    echo "$CHK_XATTR" | grep -q "same_process_hal_file"
done
echo "CHK zzdiag.sh: $(getfattr -d -m - "$CHK_MNT/bin/zzdiag.sh" 2>/dev/null || true)"
echo "CHK zzdiag.rc: $(getfattr -d -m - "$CHK_MNT/etc/init/zzdiag.rc" 2>/dev/null || true)"
cd /
umount "$CHK_MNT"
umount "$SRC_MNT"

if [ "${1:-}" = "--vendor-only" ]; then
    ls -lh "$VENDOR_OUT"
    echo "DEPLOY_VENDOR_ONLY_SUCCESS"
    exit 0
fi

echo "=== 4. Create 40.2 GiB GPT disk crdroid13-disk.img (exact A17 layout) ==="
SUPER_SZ=16777216      # 8 GiB
USERDATA_SZ=67108864   # 32 GiB
METADATA_SZ=131072     # 64 MiB
MISC_SZ=16384          # 8 MiB
VB_SZ=128              # 64 KiB
BOOT_SZ=131072         # 64 MiB
INITBOOT_SZ=16384      # 8 MiB
VENDORBOOT_SZ=131072   # 64 MiB
FRP_SZ=1024            # 512 KiB

TOTAL=$((2048 + SUPER_SZ + USERDATA_SZ + METADATA_SZ + MISC_SZ + 4*VB_SZ + BOOT_SZ + INITBOOT_SZ + VENDORBOOT_SZ + FRP_SZ + 2048))
rm -f "$DISK"
truncate -s $((TOTAL*512)) "$DISK"

S=2048
NEXT_IDX=1
declare -A PART_START
mk() {
  local name=$1 size=$2
  local start=$S end=$((S+size-1))
  PART_START[$name]=$start
  sgdisk -a 1 -n "$NEXT_IDX:$start:$end" -t "$NEXT_IDX:8300" -c "$NEXT_IDX:$name" "$DISK" >/dev/null
  S=$((end+1)); NEXT_IDX=$((NEXT_IDX+1))
}

mk super                 $SUPER_SZ
mk userdata              $USERDATA_SZ
mk metadata              $METADATA_SZ
mk misc                  $MISC_SZ
mk vbmeta_a              $VB_SZ
mk vbmeta_system_a       $VB_SZ
mk vbmeta_vendor_dlkm_a  $VB_SZ
mk vbmeta_system_dlkm_a  $VB_SZ
mk boot_a                $BOOT_SZ
mk init_boot_a           $INITBOOT_SZ
mk vendor_boot_a         $VENDORBOOT_SZ
mk frp                   $FRP_SZ

sgdisk -p "$DISK" | tail -14

echo "=== 5. Write partition images into crdroid13-disk.img ==="
write_part() {
  local name=$1 bs=$2 file=$3
  local start=${PART_START[$name]}
  local seek=$(( start*512/bs ))
  echo "[$(date +%H:%M:%S)] writing $name (sector $start) <- $(basename "$file")"
  dd if="$file" of="$DISK" bs="$bs" seek="$seek" conv=notrunc status=none
}

write_part super          1048576 "$EXT/super.raw.img"
write_part vbmeta_a       512     "$EXT/vbmeta.img"
write_part vbmeta_system_a 512    "$EXT/vbmeta_system.img"
write_part boot_a         262144  "$EXT/boot.img"
write_part init_boot_a    262144  "$EXT/init_boot.img"
write_part vendor_boot_a  262144  "$EXT/vendor_boot.img"
sync

ls -lh "$INITRD_OUT" "$VENDOR_OUT" "$DISK"
echo "DEPLOY_DISK_SUCCESS"

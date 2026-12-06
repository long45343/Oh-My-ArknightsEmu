#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""解析 Android 13 boot/init_boot/vendor_boot 镜像，导出 kernel 与 ramdisk，并可列出 cpio 内容。"""
import struct, sys, gzip, io, os
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


def align(x, a):
    return (x + a - 1) // a * a

def parse_boot(data):
    assert data[:8] == b"ANDROID!", "not boot.img"
    kernel_size, ramdisk_size, os_version, header_size = struct.unpack_from("<IIII", data, 8)
    header_version = struct.unpack_from("<I", data, 8 + 16 + 16)[0] if len(data) > 48 else 0
    # v3/v4: 8+4*4+16(reserved)+4(header_version)+1536(cmdline)
    hv = struct.unpack_from("<I", data, 8 + 16 + 16)[0]
    cmdline = data[8 + 16 + 20: 8 + 16 + 20 + 1536].split(b"\x00")[0].decode("utf-8", "replace")
    off = 4096
    kernel = data[off:off + kernel_size]
    off += align(kernel_size, 4096)
    ramdisk = data[off:off + ramdisk_size]
    return {"header_version": hv, "kernel_size": kernel_size, "ramdisk_size": ramdisk_size,
            "header_size": header_size, "cmdline": cmdline}, kernel, ramdisk

def parse_vendor_boot(data):
    assert data[:8] == b"VNDRBOOT", "not vendor_boot.img"
    (hv, page_size, kernel_addr, ramdisk_addr, vendor_ramdisk_size) = struct.unpack_from("<IIIII", data, 8)
    cmdline = data[28:28 + 2048].split(b"\x00")[0].decode("utf-8", "replace")
    tags_addr, = struct.unpack_from("<I", data, 28 + 2048)
    name = data[28 + 2048 + 4:28 + 2048 + 4 + 16].split(b"\x00")[0].decode("utf-8", "replace")
    header_size, dtb_size = struct.unpack_from("<II", data, 28 + 2048 + 4 + 16)
    dtb_addr, = struct.unpack_from("<Q", data, 28 + 2048 + 4 + 16 + 8)
    extra = {}
    if hv >= 4:
        table_size, entry_num, entry_size, bootconfig_size = struct.unpack_from("<IIII", data, 28 + 2048 + 4 + 16 + 8 + 8)
        extra = {"table_size": table_size, "entry_num": entry_num, "entry_size": entry_size,
                 "bootconfig_size": bootconfig_size}
    off = align(header_size, page_size)
    vramdisk = data[off:off + vendor_ramdisk_size]
    off += align(vendor_ramdisk_size, page_size)
    dtb = data[off:off + dtb_size]
    off += align(dtb_size, page_size)
    table = b""
    bootconfig = b""
    if hv >= 4:
        table = data[off:off + extra["table_size"]]
        off += align(extra["table_size"], page_size)
        bootconfig = data[off:off + extra["bootconfig_size"]]
    return {"header_version": hv, "page_size": page_size, "vendor_ramdisk_size": vendor_ramdisk_size,
            "cmdline": cmdline, "name": name, "dtb_size": dtb_size, "header_size": header_size, **extra}, vramdisk, dtb, table, bootconfig

def cpio_list(blob, limit=400):
    # 支持 gzip 压缩的 cpio newc
    if blob[:2] == b"\x1f\x8b":
        blob = gzip.decompress(blob)
    names = []
    i = 0
    while i + 110 <= len(blob):
        if blob[i:i + 6] not in (b"070701", b"070702"):
            break
        fields = [int(blob[i + 6 + 8 * k:i + 14 + 8 * k], 16) for k in range(13)]
        mode, filesize, namesize = fields[1], fields[6], fields[11]
        name = blob[i + 110:i + 110 + namesize - 1].decode("utf-8", "replace")
        names.append(name)
        i += align(110 + namesize, 4) + align(filesize, 4)
        if name == "TRAILER!!!":
            break
        if len(names) >= limit:
            break
    return names

def main():
    path, outdir = sys.argv[1], sys.argv[2]
    os.makedirs(outdir, exist_ok=True)
    data = open(path, "rb").read()
    base = os.path.basename(path)
    if data[:8] == b"ANDROID!":
        hdr, kernel, ramdisk = parse_boot(data)
        open(os.path.join(outdir, "kernel"), "wb").write(kernel)
        open(os.path.join(outdir, "ramdisk"), "wb").write(ramdisk)
        print(base, "boot v%d" % hdr["header_version"], "kernel=%d ramdisk=%d" % (len(kernel), len(ramdisk)))
        print("cmdline:", hdr["cmdline"][:200])
        print("ramdisk entries:", cpio_list(ramdisk, 50))
    elif data[:8] == b"VNDRBOOT":
        hdr, vram, dtb, table, bootconfig = parse_vendor_boot(data)
        open(os.path.join(outdir, "vendor_ramdisk"), "wb").write(vram)
        open(os.path.join(outdir, "dtb"), "wb").write(dtb)
        open(os.path.join(outdir, "bootconfig"), "wb").write(bootconfig)
        print(base, "vendor_boot v%d" % hdr["header_version"], "ramdisk=%d dtb=%d bootconfig=%d" % (len(vram), len(dtb), len(bootconfig)))
        print("cmdline:", hdr["cmdline"][:200])
        print("ramdisk entries:", cpio_list(vram, 80))
    else:
        print(base, "unknown magic", data[:8])

if __name__ == "__main__":
    main()

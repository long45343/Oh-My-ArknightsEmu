#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""重建 Android v4 vendor_boot 镜像（替换 vendor_ramdisk），并可直接写回整盘。

用法:
  repack_vendor_boot.py <原 vendor_boot.img> <新 vendor_ramdisk(.lz4)> <输出 img>
  可选用 --write <磁盘 img> <分区起始 LBA> <分区大小(字节)> 写回
"""
import struct
import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

from pathlib import Path

ALIGN = lambda x, a: (x + a - 1) // a * a


def parse(data):
    assert data[:8] == b"VNDRBOOT", "not vendor_boot"
    hv, page, kernel_addr, ramdisk_addr, vr_size = struct.unpack_from("<IIIII", data, 8)
    tags_addr, = struct.unpack_from("<I", data, 28 + 2048)
    header_size, dtb_size = struct.unpack_from("<II", data, 28 + 2048 + 4 + 16)
    dtb_addr, = struct.unpack_from("<Q", data, 28 + 2048 + 4 + 16 + 8)
    table_size, entry_num, entry_size, bc_size = struct.unpack_from(
        "<IIII", data, 28 + 2048 + 4 + 16 + 8 + 8)
    off = ALIGN(header_size, page)
    vr = data[off:off + vr_size]
    off += ALIGN(vr_size, page)
    dtb = data[off:off + dtb_size]
    off += ALIGN(dtb_size, page)
    table = data[off:off + table_size]
    off += ALIGN(table_size, page)
    bc = data[off:off + bc_size]
    return dict(hv=hv, page=page, header_size=header_size, dtb_size=dtb_size,
                table_size=table_size, entry_num=entry_num, entry_size=entry_size,
                bc_size=bc_size), data[:header_size], vr, dtb, table, bc


def main():
    src, newram, out = sys.argv[1], sys.argv[2], sys.argv[3]
    info, header, vr, dtb, table, bc = parse(Path(src).read_bytes())
    new_vr = Path(newram).read_bytes()
    page = info["page"]

    hdr = bytearray(header)
    struct.pack_into("<I", hdr, 24, len(new_vr))          # vendor_ramdisk_size

    # vendor_ramdisk table: 单条目，更新 size（offset 0 处）
    tbl = bytearray(table)
    if info["entry_num"] >= 1:
        struct.pack_into("<I", tbl, 0, len(new_vr))

    blob = bytes(hdr)
    blob += b"\x00" * (ALIGN(len(blob), page) - len(blob))
    blob += new_vr
    blob += b"\x00" * (ALIGN(len(blob), page) - len(blob))
    blob += dtb
    blob += b"\x00" * (ALIGN(len(blob), page) - len(blob))
    blob += bytes(tbl)
    blob += b"\x00" * (ALIGN(len(blob), page) - len(blob))
    blob += bc
    blob += b"\x00" * (ALIGN(len(blob), page) - len(blob))

    Path(out).write_bytes(blob)
    print(f"新镜像 {len(blob):,} 字节 (ramdisk {len(new_vr):,}，页 {page})")

    if "--write" in sys.argv:
        i = sys.argv.index("--write")
        disk, lba, part_size = sys.argv[i + 1], int(sys.argv[i + 2]), int(sys.argv[i + 3])
        if len(blob) > part_size:
            raise SystemExit(f"镜像 {len(blob):,} 超出分区 {part_size:,}")
        payload = blob + b"\x00" * (part_size - len(blob))
        with open(disk, "r+b") as f:
            f.seek(lba * 512)
            f.write(payload)
        print(f"已写入 {disk} @ LBA {lba}（{part_size:,} 字节）")


if __name__ == "__main__":
    main()

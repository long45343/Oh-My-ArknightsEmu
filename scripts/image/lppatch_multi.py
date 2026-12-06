#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""通用 liblp 分区替换器：把若干逻辑分区的内容换成给定镜像，放到 super 尾部空闲区，
并重写 extent / num_sectors 与 sha256 校验和。

为什么要挪位置：A14 super 里 system_a 只有 695 MB、vendor_a 只有 120 MB，
而 A15 GSI 的 system 是 2.38 GiB、重建后的 vendor 是 130 MB，原位置都放不下。
super 声明 7 GiB 而实际只用到约 1.2 GiB，尾部有 3.4 GB 以上空闲，直接搬过去即可。

用法:
  python3 lppatch_multi.py <super.raw> <out.raw> name=img [name=img ...]
例:
  python3 lppatch_multi.py super.raw super_a15.raw system_a=system_houdini.img vendor_a=vendor_nofavb.img
"""
import hashlib
import os
import struct
import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


HEADER_MAGIC = 0x414C5030
SLOT_BASE = 12288
SLOT_MAX = 65536
SECTOR = 512
ALIGN = 2048  # 1 MiB


def u32(b, o):
    return struct.unpack_from('<I', b, o)[0]


def u64(b, o):
    return struct.unpack_from('<Q', b, o)[0]


def p64(b, o, v):
    struct.pack_into('<Q', b, o, v)


def read_slots(sup):
    slots = []
    for slot in range(3):
        off = SLOT_BASE + slot * SLOT_MAX
        hdr = bytes(sup[off:off + 256])
        if len(hdr) < 256 or u32(hdr, 0) != HEADER_MAGIC:
            continue
        slots.append((slot, off, u32(hdr, 8), u32(hdr, 44)))
    return slots


def highest_used(sup, slots):
    hi = 0
    for _slot, off, hsize, tsize in slots:
        hdr = bytes(sup[off:off + hsize])
        tables = bytes(sup[off + hsize:off + hsize + tsize])
        ed = struct.unpack_from('<III', hdr, 92)
        for i in range(ed[1]):
            base = ed[0] + i * ed[2]
            hi = max(hi, u64(tables, base + 12) + u64(tables, base))
    return hi


def main():
    if len(sys.argv) < 4:
        print(__doc__)
        return 2
    src, out = sys.argv[1], sys.argv[2]
    targets = {}
    for a in sys.argv[3:]:
        name, path = a.split('=', 1)
        data = open(path, 'rb').read()
        sectors = (len(data) + SECTOR - 1) // SECTOR
        sectors = (sectors + ALIGN - 1) // ALIGN * ALIGN
        targets[name] = (data, sectors)
        print('%-12s %12d 字节 = %8d 扇区（1MiB 对齐）' % (name, len(data), sectors))

    sup = bytearray(open(src, 'rb').read())
    total = len(sup) // SECTOR
    slots = read_slots(sup)
    print('super %d 扇区 (%.2f GiB)，元数据槽 %d 个' % (total, total * SECTOR / 1024**3, len(slots)))

    pos = highest_used(sup, slots)
    placement = {}
    for name, (data, sectors) in targets.items():
        pos = (pos + ALIGN - 1) // ALIGN * ALIGN
        placement[name] = (pos, sectors)
        if pos + sectors > total:
            print('[FATAL] %s 放不下：需要到扇区 %d，super 只有 %d' % (name, pos + sectors, total), file=sys.stderr)
            return 1
        print('  %s -> 扇区 %d (%.2f GiB 处)' % (name, pos, pos * SECTOR / 1024**3))
        pos += sectors
    print('尾部用量到扇区 %d / %d' % (pos, total))

    for slot, off, hsize, tsize in slots:
        hdr = bytearray(sup[off:off + hsize])
        tables = bytearray(sup[off + hsize:off + hsize + tsize])
        pd = struct.unpack_from('<III', hdr, 80)
        ed = struct.unpack_from('<III', hdr, 92)
        changed = False
        for i in range(pd[1]):
            base = pd[0] + i * pd[2]
            name = bytes(tables[base:base + 36]).rstrip(b'\0').decode('utf-8', 'replace')
            if name not in targets:
                continue
            first_ext = u32(tables, base + 40)
            num_ext = u32(tables, base + 44)
            if num_ext != 1:
                print('[FATAL] %s 有 %d 个 extent，本脚本只处理 1 个' % (name, num_ext), file=sys.stderr)
                return 1
            eb = ed[0] + first_ext * ed[2]
            new_off, new_n = placement[name]
            p64(tables, eb, new_n)
            p64(tables, eb + 12, new_off)
            print('  slot %d: %s -> 扇区 %d，长度 %d' % (slot, name, new_off, new_n))
            changed = True
        if not changed:
            continue
        hdr[48:80] = hashlib.sha256(bytes(tables)).digest()
        hdr[12:44] = hashlib.sha256(bytes(hdr[:12]) + b'\0' * 32 + bytes(hdr[44:hsize])).digest()
        sup[off:off + hsize] = hdr
        sup[off + hsize:off + hsize + tsize] = tables

    for name, (data, _sectors) in targets.items():
        p = placement[name][0] * SECTOR
        sup[p:p + len(data)] = data
        print('写入 %s 到偏移 %d' % (name, p))

    with open(out, 'wb') as f:
        f.write(sup)
    print('完成: %s (%.2f GiB)' % (out, len(sup) / 1024**3))
    return 0


if __name__ == '__main__':
    sys.exit(main())

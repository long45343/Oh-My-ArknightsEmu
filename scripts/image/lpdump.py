#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""详细 dump liblp (super) 元数据，用于核对/修改。
用法: python scripts/image/lpdump.py super.img [--md-offset 1048576]
"""
import struct, sys, hashlib
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


GEOMETRY_MAGIC = 0x616C4467
HEADER_MAGIC = 0x414C5030


def u32(b, o):
    return struct.unpack_from('<I', b, o)[0]


def main():
    path = sys.argv[1]
    base = 0
    if '--md-offset' in sys.argv:
        base = int(sys.argv[sys.argv.index('--md-offset') + 1])
    f = open(path, 'rb')
    f.seek(base + 4096)
    geo = f.read(52)
    magic, struct_size = u32(geo, 0), u32(geo, 4)
    assert magic == GEOMETRY_MAGIC, 'bad geometry magic'
    max_size, slot_count, log_block = struct.unpack_from('<III', geo, 40)
    calc = hashlib.sha256(geo[:8] + b'\0' * 32 + geo[40:52]).digest()
    print('geometry struct_size=%d md_max=%d slots=%d log_block=%d csum_ok=%s'
          % (struct_size, max_size, slot_count, log_block, calc == geo[8:40]))

    for slot in range(slot_count):
        off = base + 12288 + slot * max_size
        f.seek(off)
        hdr = f.read(256)
        if len(hdr) < 256 or u32(hdr, 0) != HEADER_MAGIC:
            print('slot %d: no header (magic=%08x)' % (slot, u32(hdr, 0)))
            continue
        major, minor, hsize = struct.unpack_from('<HHI', hdr, 4)
        hdr_saved = hdr[12:44]
        hdr_calc = hashlib.sha256(hdr[:12] + b'\0' * 32 + hdr[44:hsize]).digest()
        tables_size = u32(hdr, 44)
        t_saved = hdr[48:80]
        f.seek(off + hsize)
        tables = f.read(tables_size)
        t_calc = hashlib.sha256(tables).digest()
        print('\n=== slot %d @0x%x v%d.%d hdr_size=%d tables_size=%d' %
              (slot, off, major, minor, hsize, tables_size))
        print('  header_csum_ok=%s tables_csum_ok=%s' %
              (hdr_calc == hdr_saved, t_calc == t_saved))

        def desc(o):
            return struct.unpack_from('<III', hdr, o)

        pd, ed, gd, bd = desc(80), desc(92), desc(104), desc(116)
        print('  tables partitions=%s extents=%s groups=%s bdevs=%s' % (pd, ed, gd, bd))

        def tab(d, size, fmt):
            o, n, es = d
            out = []
            for i in range(n):
                raw = tables[o + i * es: o + (i + 1) * es]
                out.append(struct.unpack_from(fmt, raw, 0))
            return out, es

        bdevs, _ = tab(bd, None, '<QIII36sI')
        for i, b in enumerate(bdevs):
            print('  bdev[%d] name=%r first_logical_sector=%d align=%d off=%d size=%d' %
                  (i, b[4].rstrip(b'\0').decode(), b[0], b[1], b[2], b[3]))
        groups, _ = tab(gd, None, '<36sIQ')
        for i, g in enumerate(groups):
            print('  group[%d] %r flags=%d max=%d' %
                  (i, g[0].rstrip(b'\0').decode(), g[1], g[2]))
        exts, _ = tab(ed, None, '<QIQI')
        print('  --- extents (%d) ---' % len(exts))
        for i, e in enumerate(exts):
            print('    [%2d] sectors=%-9d target_type=%d target_data=%-10d (B=%-11d) src=%d'
                  % (i, e[0], e[1], e[2], e[2] * 512, e[3]))
        parts, _ = tab(pd, None, '<36sIIII')
        print('  --- partitions (%d) ---' % len(parts))
        for p in parts:
            name = p[0].rstrip(b'\0').decode()
            attrs, fei, ne, gi = p[1], p[2], p[3], p[4]
            tot = sum(exts[k][0] for k in range(fei, fei + ne))
            print('    %-14s attrs=%d group=%d first_ext=%d n=%d sectors=%d bytes=%d'
                  % (name, attrs, gi, fei, ne, tot, tot * 512))
        print('  last_used_sector=%d  super_total_sectors=%d'
              % (max(e[2] + e[0] for e in exts), 14680064))


main()

#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""解析 Android super (liblp) 元数据，列出逻辑分区在 super 内的字节偏移/大小。"""
import struct, sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


def main(path):
    f = open(path, 'rb')
    f.seek(4096)
    geo = f.read(52)
    magic, struct_size = struct.unpack_from('<II', geo, 0)
    if magic != 0x616C4467:
        print('bad geometry magic %08x' % magic); return 1
    checksum = geo[8:40]
    max_size, slot_count, block_size = struct.unpack_from('<III', geo, 40)
    print('geometry: struct_size=%d metadata_max_size=%d slots=%d logical_block=%d'
          % (struct_size, max_size, slot_count, block_size))

    base = 4096 * 3  # 4096 保留 + primary geometry + backup geometry
    f.seek(base)
    hdr = f.read(128)
    hm, major, minor, hsize = struct.unpack_from('<IHHI', hdr, 0)
    tables_size = struct.unpack_from('<I', hdr, 76)[0]
    # tables descriptors: partitions, extents, groups, block_devices at offset 80
    parts_d = struct.unpack_from('<III', hdr, 80)
    ext_d   = struct.unpack_from('<III', hdr, 92)
    grp_d   = struct.unpack_from('<III', hdr, 104)
    bdev_d  = struct.unpack_from('<III', hdr, 116)
    if hm != 0x414C5030:
        print('bad header magic %08x' % hm); return 1
    print('header: v%d.%d header_size=%d tables_size=%d' % (major, minor, hsize, tables_size))
    print('tables: parts=%s extents=%s groups=%s bdevs=%s' % (parts_d, ext_d, grp_d, bdev_d))

    tbase = base + hsize
    def read_table(desc, fmt, size):
        off, num, esz = desc
        out = []
        for i in range(num):
            f.seek(tbase + off + i * esz)
            raw = f.read(esz)
            out.append(struct.unpack_from(fmt, raw, 0))
        return out

    # LpMetadataBlockDevice: first_logical_sector u64, alignment u32, alignment_offset u32,
    # partition_name[36], flags u32
    bdevs = read_table(bdev_d, '<QII36sI', None)
    for i, b in enumerate(bdevs):
        name = b[3].rstrip(b'\0').decode('utf-8', 'replace')
        print('block_device[%d] %s first_logical_sector=%d align=%d' % (i, name, b[0], b[1]))

    # LpMetadataPartition: name[36] attributes u32 first_extent_index u32 num_extents u32 group_index u32
    parts = read_table(parts_d, '<36sIIII', None)
    # LpMetadataExtent: num_sectors u64 target_type u32 target_data u64 target_source u32
    exts = read_table(ext_d, '<QIQI', None)
    for p in parts:
        name = p[0].rstrip(b'\0').decode('utf-8', 'replace')
        attrs, fei, ne, gi = p[1], p[2], p[3], p[4]
        rows = []
        for k in range(fei, fei + ne):
            ns, tt, td, ts = exts[k]
            # target_type 0 = linear (LINEAR), target_data = physical sector on block device ts
            rows.append((ns, tt, td, ts))
        for (ns, tt, td, ts) in rows:
            print('%-16s sectors=%-9d bytes=%-12d offset=%-12d type=%d source=%d'
                  % (name, ns, ns * 512, td * 512, tt, ts))
    return 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1]))

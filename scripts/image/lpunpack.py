#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""最小 liblp 解析/提取器（替代 lpunpack）。
用法：
  python scripts/image/lpunpack.py super.img --list
  python scripts/image/lpunpack.py super.img --extract vendor_a --out vendor_a.img
  python scripts/image/lpunpack.py super.img --extract-all --outdir parts
"""
import argparse, os, struct, sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


GEOMETRY_MAGIC = 0x616C4467
HEADER_MAGIC = 0x414C5030


def parse(super_path):
    f = open(super_path, "rb")
    f.seek(4096)
    g = f.read(4096)
    magic, struct_size = struct.unpack_from("<II", g, 0)
    if magic != GEOMETRY_MAGIC:
        raise SystemExit("bad geometry magic 0x%08x" % magic)
    metadata_max_size, metadata_slot_count, logical_block_size = struct.unpack_from("<III", g, 40)
    # 布局：4096=geometry，8192=geometry 备份，12288 起是 metadata slot
    meta_off = 12288
    f.seek(meta_off)
    hdr = f.read(256)
    magic, major, minor, header_size = struct.unpack_from("<IHHI", hdr, 0)
    if magic != HEADER_MAGIC:
        raise SystemExit("bad metadata header magic 0x%08x" % magic)
    tables_size = struct.unpack_from("<I", hdr, 44)[0]
    # table descriptors: partitions at 48, extents 60, groups 72, block_devices 84
    def desc(off):
        return struct.unpack_from("<III", hdr, off)
    p_off, p_num, p_size = desc(80)
    e_off, e_num, e_size = desc(92)
    gr_off, gr_num, gr_size = desc(104)
    b_off, b_num, b_size = desc(116)
    tables = f.read(tables_size)  # 偏移相对表区起点
    def table(off, num, size):
        base = off
        return [tables[base + i * size: base + (i + 1) * size] for i in range(num)]
    parts = []
    for raw in table(p_off, p_num, p_size):
        name = raw[:36].split(b"\x00")[0].decode()
        attrs, first, n, group = struct.unpack_from("<IIII", raw, 36)
        parts.append({"name": name, "first_extent": first, "num_extents": n, "attrs": attrs})
    extents = []
    for raw in table(e_off, e_num, e_size):
        num_sectors, target_type, target_data, target_source = struct.unpack_from("<QIQI", raw, 0)
        extents.append({"sectors": num_sectors, "type": target_type,
                        "target_data": target_data, "source": target_source})
    groups = []
    for raw in table(gr_off, gr_num, gr_size):
        name = raw[:36].split(b"\x00")[0].decode()
        flags, maximum = struct.unpack_from("<IQ", raw, 36)
        groups.append({"name": name, "flags": flags, "max": maximum})
    for p in parts:
        p["extents"] = extents[p["first_extent"]: p["first_extent"] + p["num_extents"]]
    return f, logical_block_size, parts, groups


def extract(f, part, out_path):
    total = sum(e["sectors"] for e in part["extents"]) * 512
    with open(out_path, "wb") as o:
        for e in part["extents"]:
            n = e["sectors"] * 512
            if e["type"] == 0:
                f.seek(e["target_data"] * 512)
                left = n
                while left:
                    chunk = f.read(min(left, 8 * 1024 * 1024))
                    if not chunk:
                        raise SystemExit("short read in %s" % part["name"])
                    o.write(chunk)
                    left -= len(chunk)
            else:
                o.write(b"\x00" * n)
    return total


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("super_img")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--extract")
    ap.add_argument("--extract-all", action="store_true")
    ap.add_argument("--out")
    ap.add_argument("--outdir", default="parts")
    a = ap.parse_args()
    f, lbs, parts, groups = parse(a.super_img)
    if a.list:
        print("logical_block_size", lbs, "groups", [g["name"] for g in groups])
        for p in parts:
            size = sum(e["sectors"] for e in p["extents"]) * 512
            print("%-24s %12d bytes  extents=%d" % (p["name"], size, len(p["extents"])))
    if a.extract:
        target = next((p for p in parts if p["name"] == a.extract), None)
        if not target:
            raise SystemExit("partition not found: " + a.extract)
        n = extract(f, target, a.out)
        print("extracted", a.extract, n, "bytes ->", a.out)
    if a.extract_all:
        os.makedirs(a.outdir, exist_ok=True)
        for p in parts:
            out = os.path.join(a.outdir, p["name"] + ".img")
            n = extract(f, p, out)
            print("extracted", p["name"], n)


if __name__ == "__main__":
    main()

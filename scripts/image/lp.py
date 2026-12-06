#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""极简 liblp 解析/提取工具。

用法:
  lp.py dump    <super_raw.img>
  lp.py extract <super_raw.img> <分区名> <输出img>

只处理 target_type == 0（线性映射到 super 内部）的 extent。

布局（liblp）:
  4096  主 geometry (magic 0x616c4467)
  8192  备 geometry
  12288 元数据槽 0 (magic 0x414c5030)
  表描述符里的 offset 是相对「元数据起始」的字节偏移。
"""
import struct
import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


GEOM_OFF = 4096
GEOM_MAGIC = 0x616C4467
META_MAGIC = 0x414C5030
META_OFF = 12288

PART_ENTRY = 52   # name[36] + attrs4 + first_extent4 + num_extents4 + group4
EXT_ENTRY = 24    # num_sectors8 + target_type4 + target_data8 + target_source4


def read_geometry(f):
    f.seek(GEOM_OFF)
    buf = f.read(52)
    magic = struct.unpack_from("<I", buf, 0)[0]
    if magic != GEOM_MAGIC:
        raise SystemExit("bad geometry magic %#x" % magic)
    max_size, slot_count, lb = struct.unpack_from("<III", buf, 40)
    return {"metadata_max_size": max_size, "slot_count": slot_count,
            "logical_block_size": lb}


def read_metadata(f, geo):
    f.seek(META_OFF)
    buf = f.read(geo["metadata_max_size"])
    magic = struct.unpack_from("<I", buf, 0)[0]
    if magic != META_MAGIC:
        raise SystemExit("bad metadata magic %#x" % magic)
    major, minor = struct.unpack_from("<HH", buf, 4)
    header_size = struct.unpack_from("<I", buf, 8)[0]
    tables_size = struct.unpack_from("<I", buf, 44)[0]
    descs = []
    for i in range(4):
        off, num, esize = struct.unpack_from("<III", buf, 80 + i * 12)
        descs.append({"off": off, "num": num, "esize": esize})
    return {"buf": buf, "major": major, "minor": minor,
            "header_size": header_size, "tables_size": tables_size,
            "descs": descs}


def parse_partitions(md):
    d = md["descs"][0]
    buf = md["buf"]
    out = []
    for i in range(d["num"]):
        base = md["header_size"] + d["off"] + i * d["esize"]
        raw = buf[base:base + 36]
        name = raw.split(b"\0")[0].decode("utf-8", "replace")
        attrs, first_ext, n_ext, grp = struct.unpack_from("<IIII", buf, base + 36)
        out.append({"name": name, "attrs": attrs, "first_extent": first_ext,
                    "num_extents": n_ext, "group": grp})
    return out


def parse_extents(md):
    d = md["descs"][1]
    buf = md["buf"]
    out = []
    for i in range(d["num"]):
        base = md["header_size"] + d["off"] + i * d["esize"]
        nsec, ttype, tdata, tsrc = struct.unpack_from("<QIQI", buf, base)
        out.append({"num_sectors": nsec, "target_type": ttype,
                    "target_data": tdata, "target_source": tsrc})
    return out


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    cmd = sys.argv[1]
    with open(sys.argv[2], "rb") as f:
        geo = read_geometry(f)
        md = read_metadata(f, geo)
    parts = parse_partitions(md)
    exts = parse_extents(md)

    if cmd == "dump":
        print("geometry:", geo)
        print("metadata: major=%d minor=%d header_size=%d tables=%d"
              % (md["major"], md["minor"], md["header_size"], md["tables_size"]))
        print("groups=%d block_devices=%d" % (md["descs"][2]["num"],
                                              md["descs"][3]["num"]))
        max_end = 0
        print("%-16s %12s %8s" % ("name", "size_MiB", "extents"))
        for p in parts:
            total = 0
            for k in range(p["num_extents"]):
                e = exts[p["first_extent"] + k]
                total += e["num_sectors"]
                max_end = max(max_end, e["target_data"] + e["num_sectors"])
            print("%-16s %12.1f %8d" % (p["name"], total * 512 / 1048576.0,
                                        p["num_extents"]))
        print("\n最远占用: %.2f GiB (%.0f 扇区)"
              % (max_end * 512 / 1073741824.0, max_end))
    elif cmd == "extract":
        if len(sys.argv) < 5:
            raise SystemExit(__doc__)
        want, out_path = sys.argv[3], sys.argv[4]
        part = next((p for p in parts if p["name"] == want), None)
        if not part:
            raise SystemExit("找不到 %s；现有: %s"
                             % (want, ", ".join(p["name"] for p in parts)))
        total = 0
        with open(sys.argv[2], "rb") as f, open(out_path, "wb") as g:
            for k in range(part["num_extents"]):
                e = exts[part["first_extent"] + k]
                if e["target_type"] != 0:
                    raise SystemExit("不支持 target_type=%d" % e["target_type"])
                total += e["num_sectors"]
                f.seek(e["target_data"] * 512)
                g.write(f.read(e["num_sectors"] * 512))
        print("%s -> %s  (%.1f MiB, %d extents)"
              % (want, out_path, total * 512 / 1048576.0, part["num_extents"]))
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()

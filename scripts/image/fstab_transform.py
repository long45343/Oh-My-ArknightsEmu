#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A16 ramdisk fstab 变换：去掉全部 avb 选项，vendor 改挂 /dev/block/vdb。
fstab 字段: <src> <mnt_point> <type> <mnt_flags> <fs_mgr_flags...>
"""
import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


src, dst = sys.argv[1], sys.argv[2]
lines = open(src, encoding='utf-8').read().splitlines()
out = []
for ln in lines:
    s = ln.strip()
    if not s or s.startswith('#'):
        out.append(ln)
        continue
    f = s.split()
    if len(f) < 5:
        out.append(ln)
        continue
    source, mountpoint, fstype, mntflags, fsflags = f[0], f[1], f[2], f[3], f[4]
    tail = f[5:]
    kept = [o for o in fsflags.split(',')
            if not (o == 'avb' or o.startswith('avb=') or o.startswith('avb_keys='))]
    if source == 'vendor' and mountpoint == '/vendor':
        if fstype != 'erofs':
            continue
        out.append('/dev/block/vdb /vendor erofs ro,noatime wait,first_stage_mount')
        continue
    row = '%s %s %s %s %s' % (source, mountpoint, fstype, mntflags, ','.join(kept))
    if tail:
        row += ' ' + ' '.join(tail)
    out.append(row)
text = '\n'.join(out).rstrip('\n') + '\n'
open(dst, 'w', encoding='utf-8', newline='\n').write(text)
print('原始 %d 行 -> 新 %d 行, %d 字节' % (len(lines), len(out), len(text.encode())))

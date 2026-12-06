#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""给解包出来的 vendor 树按 plat/vendor file_contexts 打 SELinux 标签。

用法: label_vendor.py <tree> <plat_file_contexts> <vendor_file_contexts>
规则里的路径是设备路径（/(vendor|system/vendor)/... 或 /vendor/...），
脚本把树内文件映射成 /vendor/<rel> 再匹配，取“最具体”的规则。
"""
import os
import re
import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


tree, plat, vend = sys.argv[1], sys.argv[2], sys.argv[3]

rules = []  # (compiled_regex, ctx, specificity, index)
idx = 0
for path in (plat, vend):
    with open(path, encoding="utf-8", errors="replace") as f:
        for raw in f:
            s = raw.strip()
            if not s or s.startswith("#"):
                continue
            parts = s.split()
            if len(parts) < 2:
                continue
            pat, ctx = parts[0], parts[-1]
            try:
                rx = re.compile(pat)
            except re.error:
                continue
            spec = len(re.sub(r"[.^$*+?{}\[\]\\|()]", "", pat))
            rules.append((rx, ctx, spec, idx))
            idx += 1

applied = 0
skipped = 0
for root, dirs, files in os.walk(tree):
    for name in dirs + files:
        full = os.path.join(root, name)
        rel = os.path.relpath(full, tree)
        devpath = "/vendor" if rel == "." else "/vendor/" + rel.replace(os.sep, "/")
        best = None
        for rx, ctx, spec, i in rules:
            if rx.fullmatch(devpath):
                key = (spec, i)
                if best is None or key > best[0]:
                    best = (key, ctx)
        if not best:
            skipped += 1
            continue
        try:
            os.setxattr(full, "security.selinux",
                        (best[1] + "\x00").encode(), follow_symlinks=False)
            applied += 1
        except OSError as e:
            skipped += 1
            if skipped <= 3:
                print(f"  setxattr 失败 {devpath}: {e}")

print(f"已打标签 {applied} 个，未匹配/失败 {skipped} 个")

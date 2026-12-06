#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""按 Android file_contexts 给目录树刷 security.selinux 标签。

用 fsck.erofs --extract 解包出来的树会丢掉 xattr，而 mkfs.erofs 1.7.1 的
--file-contexts 在本机实测不生效，所以自己算。

匹配规则：libselinux 对同一路径取「最后一条匹配的正则」（因此后面的规则可覆盖前面的）。
"""
import os
import re
import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


CTX_FILE = sys.argv[1]
ROOT = sys.argv[2]           # 解包出来的目录
DEV_PREFIX = sys.argv[3]     # 例如 /vendor
DEFAULT_CTX = sys.argv[4] if len(sys.argv) > 4 else "u:object_r:vendor_file:s0"


def load_rules(path):
    rules = []
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split()
            if len(parts) < 2:
                continue
            pat, ctx = parts[0], parts[1]
            try:
                rules.append((re.compile(pat + r"\Z"), ctx))
            except re.error:
                continue
    return rules


def main():
    rules = load_rules(CTX_FILE)
    print("规则数:", len(rules))
    hit = 0
    miss = 0
    for dirpath, dirnames, filenames in os.walk(ROOT):
        rel = os.path.relpath(dirpath, ROOT)
        entries = [dirpath]
        entries += [os.path.join(dirpath, n) for n in filenames]
        for p in entries:
            r = os.path.relpath(p, ROOT)
            dev = DEV_PREFIX if r == "." else DEV_PREFIX + "/" + r.replace(os.sep, "/")
            ctx = None
            for rx, c in rules:
                if rx.match(dev):
                    ctx = c          # 不 break：取最后一条匹配
            if ctx is None:
                ctx = DEFAULT_CTX
                miss += 1
            else:
                hit += 1
            if os.path.islink(p):
                continue             # 软链不刷
            try:
                os.setxattr(p, b"security.selinux", ctx.encode())
            except OSError as e:
                print("  !! %s: %s" % (dev, e))
    print("命中规则: %d，落到默认 %s: %d" % (hit, DEFAULT_CTX, miss))


if __name__ == "__main__":
    main()

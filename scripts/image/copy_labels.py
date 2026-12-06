#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从原始 erofs 镜像（已挂载）把 security.* xattr 逐路径拷到解包目录上。

比按 file_contexts 猜更可靠：原镜像的标签是构建时算好的。
解包目录里多出来的新文件（原镜像没有的），继承其父目录的标签。

用法: copy_labels.py <原镜像挂载点> <目标目录> [DEV_PREFIX]
"""
import os
import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


SRC = sys.argv[1]
DST = sys.argv[2]
DEV_PREFIX = sys.argv[3] if len(sys.argv) > 3 else "/vendor"
KEYS = (b"security.selinux", b"security.capability")


def read_xattrs(path):
    out = {}
    try:
        names = os.listxattr(path, follow_symlinks=False)
    except OSError:
        return out
    for n in names:
        nb = n.encode() if isinstance(n, str) else n
        if nb in KEYS:
            try:
                out[nb] = os.getxattr(path, nb, follow_symlinks=False)
            except OSError:
                pass
    return out


def main():
    copied = 0
    inherited = 0
    missing = 0
    for dirpath, _dirnames, filenames in os.walk(DST):
        rel_dir = os.path.relpath(dirpath, DST)
        src_dir = SRC if rel_dir == "." else os.path.join(SRC, rel_dir)
        parent_x = read_xattrs(src_dir) if os.path.isdir(src_dir) else {}
        # 目录自身
        targets = [dirpath] + [os.path.join(dirpath, n) for n in filenames]
        for p in targets:
            r = os.path.relpath(p, DST)
            sp = SRC if r == "." else os.path.join(SRC, r)
            x = read_xattrs(sp) if os.path.exists(sp) else {}
            if x:
                for k, v in x.items():
                    try:
                        os.setxattr(p, k, v, follow_symlinks=False)
                    except OSError:
                        pass
                copied += 1
            elif parent_x:
                for k, v in parent_x.items():
                    try:
                        os.setxattr(p, k, v, follow_symlinks=False)
                    except OSError:
                        pass
                inherited += 1
                print("  继承父目录标签: %s%s <- %s"
                      % (DEV_PREFIX, "/" + r if r != "." else "", parent_x.get(b"security.selinux", b"?").decode()))
            else:
                missing += 1
    print("原文拷贝: %d，继承: %d，无来源: %d" % (copied, inherited, missing))


if __name__ == "__main__":
    main()

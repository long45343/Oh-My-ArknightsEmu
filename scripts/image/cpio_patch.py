#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""在原 cpio(newc) 归档里等长覆盖指定文件内容，不改变任何结构。
用法: cpio_patch.py <in.cpio> <out.cpio> <entry-name> <new-content-file>
"""
import sys, os
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


def align4(n):
    return (n + 3) & ~3

def parse(data):
    off = 0
    entries = []
    while off + 110 <= len(data):
        hdr = data[off:off + 110]
        if hdr[:6] not in (b'070701', b'070702'):
            break
        def f(i):
            return int(hdr[6 + i * 8: 6 + (i + 1) * 8], 16)
        filesize = f(6)
        namesize = f(11)
        name = data[off + 110: off + 110 + namesize - 1].decode('utf-8', 'replace')
        name_pad = align4(110 + namesize)
        data_off = off + name_pad
        entries.append((name, data_off, filesize))
        off = data_off + align4(filesize)
        if name == 'TRAILER!!!':
            break
    return entries

def main():
    src, dst, name, content_file = sys.argv[1:5]
    data = bytearray(open(src, 'rb').read())
    new = open(content_file, 'rb').read()
    entries = parse(bytes(data))
    hits = [(n, o, s) for (n, o, s) in entries if n == name]
    if not hits:
        print('NOT FOUND:', name)
        return 1
    for (n, o, s) in hits:
        if len(new) > s:
            print('新内容(%d)比原文件(%d)长，无法等长覆盖' % (len(new), s))
            return 1
        # 用 '#' 注释补齐（fstab 解析器会跳过），并保证以换行结尾
        pad_len = s - len(new)
        pad = b''
        if pad_len:
            pad = b'\n' if not new.endswith(b'\n') else b''
            pad_len -= len(pad)
            if pad_len > 0:
                pad += b'#' + b'\n' * 0  # 占位避免空补
                pad_len -= 1
                pad += b'\n' * 0
                if pad_len > 0:
                    pad += b'#' * pad_len
        blob = new + pad
        assert len(blob) == s, (len(blob), s)
        data[o:o + s] = blob
        print('patched %s at offset %d size %d' % (n, o, s))
    open(dst, 'wb').write(bytes(data))
    return 0

if __name__ == '__main__':
    sys.exit(main())

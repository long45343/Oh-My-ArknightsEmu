#!/bin/bash
# 检查 WSL 侧构建/解包需要的工具是否齐全
miss=0
for t in sgdisk dd truncate simg2img lz4 cpio python3 mkfs.erofs fsck.erofs dump.erofs; do
  if command -v "$t" >/dev/null 2>&1; then
    echo "[有] $t"
  else
    echo "[缺] $t"
    miss=$((miss + 1))
  fi
done
exit $miss

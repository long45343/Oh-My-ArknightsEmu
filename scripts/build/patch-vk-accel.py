#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# 把 gfxstream 生成代码里「ray-tracing pipeline features」的同族实现，复制一份改成
# 「acceleration structure features」。只做名字与字段的顺序替换（两边都是 5 个 VkBool32）。
#
# 用法:
#   python3 patch_vk_accel.py --dry-run   # 只报告将插入哪些块
#   python3 patch_vk_accel.py             # 实际写入
import os
import re
import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parents[2]
COMMON = Path(os.environ.get(
    "GFX_COMMON",
    _REPO_ROOT / "src/aosp/hardware/google/gfxstream/host/vulkan/cereal/common"))

SRC_T = "VkPhysicalDeviceRayTracingPipelineFeaturesKHR"
DST_T = "VkPhysicalDeviceAccelerationStructureFeaturesKHR"
SRC_ST = "VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_RAY_TRACING_PIPELINE_FEATURES_KHR"
DST_ST = "VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_FEATURES_KHR"

# 按长度从长到短，避免 rayTracingPipeline 是其它字段的前缀导致误替换
FIELD_MAP = [
    ("rayTracingPipelineShaderGroupHandleCaptureReplayMixed",
     "descriptorBindingAccelerationStructureUpdateAfterBind"),
    ("rayTracingPipelineShaderGroupHandleCaptureReplay",
     "accelerationStructureCaptureReplay"),
    ("rayTracingPipelineTraceRaysIndirect", "accelerationStructureHostCommands"),
    ("rayTraversalPrimitiveCulling", "accelerationStructureIndirectBuild"),
    ("rayTracingPipeline", "accelerationStructure"),
]

FILES = [
    "goldfish_vk_marshaling.h",
    "goldfish_vk_marshaling.cpp",
    "goldfish_vk_reserved_marshaling.h",
    "goldfish_vk_reserved_marshaling.cpp",
]


def convert(text: str) -> str:
    out = text.replace(SRC_ST, DST_ST).replace(SRC_T, DST_T)
    for a, b in FIELD_MAP:
        out = out.replace(a, b)
    return out


def find_units(lines):
    """返回 [(start, end_exclusive, kind)]，只包含引用同族结构体的块。"""
    units = []
    i = 0
    n = len(lines)
    while i < n:
        line = lines[i]
        # 1) 函数定义 / 声明
        m = re.match(r"^(void|size_t)\s+(un)?marshal_(\w+|reservedunmarshal_\w+)\s*\(", line)
        if m and SRC_T in line:
            j = i
            while j < n and not lines[j].rstrip().endswith("{"):
                j += 1
            # 找到函数体结束（列 0 的 }）
            k = j + 1
            while k < n and lines[k].rstrip() != "}":
                k += 1
            units.append((i, k + 1, "func"))
            i = k + 1
            continue
        if line.startswith(("void ", "size_t ")) and SRC_T in line and ";" in line:
            units.append((i, i + 1, "decl"))
            i += 1
            continue
        # 2) switch 里的 case 块
        if re.match(r"^\s*case\s+" + re.escape(SRC_ST) + r"\s*:", line):
            indent = len(line) - len(line.lstrip())
            j = i + 1
            while j < n:
                s = lines[j]
                if s.strip() in ("}", "break;") and (len(s) - len(s.lstrip())) <= indent:
                    if s.strip() == "}":
                        break
                j += 1
            # 继续到与 case 同缩进的 }
            while j < n and not (lines[j].strip() == "}" and
                                 (len(lines[j]) - len(lines[j].lstrip())) == indent):
                j += 1
            units.append((i, j + 1, "case"))
            i = j + 1
            continue
        i += 1
    return units


def main():
    dry = "--dry-run" in sys.argv
    total = 0
    for name in FILES:
        p = COMMON / name
        text = p.read_text(encoding="utf-8", errors="surrogateescape")
        if DST_T in text:
            print(f"[skip] {name} 已包含目标结构体")
            continue
        lines = text.splitlines(keepends=True)
        units = find_units(lines)
        if not units:
            print(f"[warn] {name} 没找到可复制的块")
            continue
        # 从后往前插入，避免行号漂移
        for start, end, kind in reversed(units):
            block = "".join(lines[start:end])
            new_block = convert(block)
            lines[end:end] = [new_block if new_block.endswith("\n") else new_block + "\n"]
        out = "".join(lines)
        if dry:
            print(f"[dry] {name}: 将插入 {len(units)} 个块 "
                  f"({', '.join(k for _, _, k in units)})")
        else:
            p.write_text(out, encoding="utf-8", errors="surrogateescape")
            print(f"[ok ] {name}: 插入 {len(units)} 个块")
        total += len(units)
    print(f"合计 {total} 个块" + ("（未写入）" if dry else ""))


if __name__ == "__main__":
    main()

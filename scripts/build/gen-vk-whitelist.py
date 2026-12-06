#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 gfxstream 生成表推导“不支持的结构体”，映射到设备扩展，输出排除列表头文件。

用法：
  python scripts/build/gen-vk-whitelist.py [--gfxstream PATH] [--out FILE]
"""
import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")
import argparse, re, xml.etree.ElementTree as ET
from pathlib import Path

def snake(name: str) -> str:
    s = re.sub(r'(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])', '_', name)
    return s.upper()

def supported_struct_types(cpp: Path) -> set:
    txt = cpp.read_text(encoding='utf-8', errors='replace')
    return set(re.findall(r'case (VK_STRUCTURE_TYPE_[A-Z0-9_]+):', txt))

def main():
    ap = argparse.ArgumentParser()
    repo_root = Path(__file__).resolve().parents[2]
    ap.add_argument('--gfxstream', default=str(repo_root / 'src/aosp/hardware/google/gfxstream'))
    ap.add_argument('--out', default=None)
    args = ap.parse_args()

    root = Path(args.gfxstream)
    structs_cpp = root / 'host/vulkan/cereal/common/goldfish_vk_extension_structs.cpp'
    vk_xml = root / 'codegen/vulkan/vulkan-docs-next/xml/vk.xml'

    supported = supported_struct_types(structs_cpp)
    print('supported sTypes:', len(supported))

    tree = ET.parse(vk_xml)
    xml_root = tree.getroot()

    struct_names = set()
    for t in xml_root.findall('./types/type'):
        if t.get('category') == 'struct' and t.get('name'):
            struct_names.add(t.get('name'))

    unsupported_ext = {}
    for ext in xml_root.findall('./extensions/extension'):
        name = ext.get('name')
        if not name:
            continue
        props = []
        for req in ext.findall('./require'):
            for ty in req.findall('./type'):
                tn = ty.get('name')
                if tn and tn in struct_names and tn.startswith('VkPhysicalDevice') and \
                   ('Properties' in tn or 'Features' in tn):
                    props.append(tn)
        missing = []
        for tn in props:
            st = 'VK_STRUCTURE_TYPE_' + snake(tn)[2:]  # 去掉 VK_
            # snake("VkPhysicalDeviceFooEXT") -> VK_PHYSICAL_DEVICE_FOO_EXT
            if st not in supported:
                missing.append(tn)
        if missing:
            unsupported_ext[name] = missing

    lines = [
        '// 自动生成：请勿手改。生成脚本 scripts/build/gen-vk-whitelist.py',
        '#pragma once',
        '',
        'static const char* kGeneratedUnsupportedDeviceExtensions[] = {',
    ]
    for name in sorted(unsupported_ext):
        lines.append(f'    "{name}",')
    lines.append('};')
    lines.append('')
    lines.append('static const char* kGeneratedUnsupportedReason[][2] = {')
    for name in sorted(unsupported_ext):
        reason = ','.join(unsupported_ext[name][:3]).replace('"', '')
        lines.append(f'    {{"{name}", "{reason}"}},')
    lines.append('};')
    (Path(args.out) if args.out else root / "host/vulkan/generated_unsupported_extensions.h").write_text('\n'.join(lines) + '\n', encoding='utf-8')
    print('unsupported extensions:', len(unsupported_ext))
    for n in sorted(unsupported_ext)[:20]:
        print(' ', n, '<-', unsupported_ext[n][:2])

if __name__ == '__main__':
    main()

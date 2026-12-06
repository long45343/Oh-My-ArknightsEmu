#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""扫描 berberis 仓库里所有 Android.bp，抽取模块定义（name/srcs/static_libs/include）。

不是完整的 Blueprint 解析器：只做括号匹配 + 关键字段正则，足够生成一份
"需要哪些源文件"的清单，用来手工/NDK 构建 libberberis_arm64.so。
"""
import json
import re
import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

import tempfile
from pathlib import Path

ROOT = Path(sys.argv[1] if len(sys.argv) > 1 else ".")
FIELD = re.compile(r'(name|srcs|static_libs|shared_libs|header_libs|whole_static_libs|'
                   r'local_include_dirs|export_include_dirs|cflags|generated_headers|defaults)\s*:\s*')


def match_block(text, start):
    """从 start 处的 '{' 开始做括号匹配，返回 (内容, 结束位置)。"""
    depth = 0
    i = start
    while i < len(text):
        c = text[i]
        if c == '{':
            depth += 1
        elif c == '}':
            depth -= 1
            if depth == 0:
                return text[start + 1:i], i + 1
        i += 1
    return text[start + 1:], len(text)


def parse_fields(body):
    """把块体按顶层逗号切分，抽取需要的字段。"""
    out = {}
    depth = 0
    cur = []
    parts = []
    for c in body:
        if c in '{([':
            depth += 1
        elif c in '})]':
            depth -= 1
        if c == ',' and depth == 0:
            parts.append(''.join(cur))
            cur = []
            continue
        cur.append(c)
    parts.append(''.join(cur))

    for p in parts:
        m = FIELD.match(p.strip())
        if not m:
            continue
        key = m.group(1)
        val = p.strip()[m.end():].strip()
        if val.startswith('"') and val.endswith('"'):
            out[key] = val.strip('"')
        elif val.startswith('['):
            out[key] = re.findall(r'"([^"]*)"', val)
    return out


def main():
    modules = {}
    for bp in ROOT.rglob("Android.bp"):
        text = bp.read_text(errors="replace")
        for m in re.finditer(r'^\s*(cc_library\w*|filegroup|python_binary_host|genrule)\s*\{', text, re.M):
            kind = m.group(1)
            start = text.index('{', m.start())
            body, _ = match_block(text, start)
            fields = parse_fields(body)
            # arch.x86_64 里还挂着真正的翻译器库，这里单独抽出来合并
            m_arch = re.search(r'arch\s*:\s*\{', body)
            if m_arch:
                arch_body, _ = match_block(body, body.index('{', m_arch.start()))
                m_x64 = re.search(r'x86_64\s*:\s*\{', arch_body)
                if m_x64:
                    x64_body, _ = match_block(arch_body, arch_body.index('{', m_x64.start()))
                    x64 = parse_fields(x64_body)
                    for key in ("static_libs", "whole_static_libs", "shared_libs", "srcs"):
                        if key in x64:
                            fields.setdefault(key, [])
                            fields[key] = list(fields[key]) + list(x64[key])
            name = fields.get("name")
            if not name:
                continue
            fields["_kind"] = kind
            fields["_bp"] = str(bp.relative_to(ROOT))
            modules[name] = fields

    # 合并 defaults：defaults 先展开，模块自身字段覆盖
    def resolve(name, seen=None):
        seen = seen or set()
        if name in seen or name not in modules:
            return {}
        seen.add(name)
        m = modules[name]
        merged = {}
        for d in m.get("defaults", []) or []:
            merged.update({k: v for k, v in resolve(d, seen).items() if not k.startswith("_")})
        for k, v in m.items():
            merged[k] = v
        if "srcs" in m or "srcs" not in merged:
            merged["srcs"] = m.get("srcs", merged.get("srcs", []))
        return merged

    for n in list(modules):
        modules[n]["_resolved"] = resolve(n)

    out = Path(sys.argv[2] if len(sys.argv) > 2 else str(Path(tempfile.gettempdir()) / "berberis_modules.json"))
    out.write_text(json.dumps(modules, indent=1, ensure_ascii=False), encoding="utf-8")

    libs = {k: v for k, v in modules.items() if k.startswith("libberberis")}
    print(f"共 {len(modules)} 个模块，其中 libberberis* {len(libs)} 个；清单写入 {out}")
    for name in sorted(libs):
        v = libs[name]
        print(f"  {name:<52} srcs={len(v.get('srcs', [])):<3} "
              f"static={len(v.get('static_libs', []))} bp={v['_bp']}")


if __name__ == "__main__":
    main()

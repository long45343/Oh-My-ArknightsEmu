#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""极简 Android.bp(Blueprint) 解析器，只覆盖本工程用得到的语法子集。

支持：模块块（`cc_library_static { ... }`）、字典/列表/字符串/布尔/数字、
`defaults` 合并、`arch.<arch>` 与 `target.<os>` 覆盖、`filegroup` 展开。
不支持（本工程用不到）：顶层变量赋值、`+` 拼接、soong_config 求值。

用途：把 libberberis_arm64 的 59 个模块定义还原成一份可直接编译的清单。
"""

import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")
import re

TOKEN = re.compile(
    r"""
    (?P<ws>\s+)
  | (?P<comment>//[^\n]*|/\*.*?\*/)
  | (?P<string>"(?:[^"\\]|\\.)*")
  | (?P<number>-?\d+)
  | (?P<ident>[A-Za-z_][A-Za-z0-9_.\-]*)
  | (?P<symbol>[{}\[\]:,=+()])
""",
    re.VERBOSE | re.DOTALL,
)


def tokenize(text):
    pos = 0
    out = []
    while pos < len(text):
        m = TOKEN.match(text, pos)
        if not m:
            raise ValueError(f"无法解析的字符 @{pos}: {text[pos:pos+40]!r}")
        pos = m.end()
        kind = m.lastgroup
        if kind in ("ws", "comment"):
            continue
        val = m.group()
        if kind == "string":
            out.append(("str", bytes(val[1:-1], "utf-8").decode("unicode_escape")))
        elif kind == "number":
            out.append(("num", int(val)))
        elif kind == "ident":
            if val in ("true", "false"):
                out.append(("bool", val == "true"))
            else:
                out.append(("id", val))
        else:
            out.append(("sym", val))
    return out


class Parser:
    def __init__(self, text, path="<bp>"):
        self.t = tokenize(text)
        self.i = 0
        self.path = path

    def peek(self):
        return self.t[self.i] if self.i < len(self.t) else (None, None)

    def take(self, want=None):
        tok = self.peek()
        if want is not None and tok[1] != want:
            raise ValueError(f"{self.path}: 期待 {want!r}，得到 {tok!r}")
        self.i += 1
        return tok

    def parse_top(self):
        """返回 [(module_type, dict)]，忽略 package/soong_namespace。"""
        mods = []
        while self.i < len(self.t):
            kind, name = self.take()
            if kind != "id":
                raise ValueError(f"{self.path}: 顶层出现非标识符 {name!r}")
            if self.peek()[1] == "=":  # 顶层变量赋值，跳过（本工程用不到）
                while self.i < len(self.t) and self.t[self.i][1] != "\n":
                    if self.t[self.i][1] in ("{",):
                        self._skip_block()
                    else:
                        self.i += 1
                    if self.peek() == (None, None):
                        break
                continue
            self.take("{")
            body = self.parse_map()
            if name not in ("package", "soong_namespace"):
                mods.append((name, body))
        return mods

    def _skip_block(self):
        depth = 0
        while self.i < len(self.t):
            v = self.take()[1]
            if v == "{":
                depth += 1
            elif v == "}":
                depth -= 1
                if depth == 0:
                    return

    def parse_map(self):
        d = {}
        while True:
            kind, val = self.peek()
            if val == "}":
                self.i += 1
                return d
            if kind is None:
                raise ValueError(f"{self.path}: 块未闭合")
            key = self.take()[1]
            self.take(":")
            d[key] = self.parse_value()
            if self.peek()[1] == ",":
                self.i += 1

    def parse_value(self):
        kind, val = self.take()
        if kind == "str" or kind == "num" or kind == "bool":
            return val
        if val == "[":
            items = []
            while self.peek()[1] != "]":
                items.append(self.parse_value())
                if self.peek()[1] == ",":
                    self.i += 1
            self.i += 1
            return items
        if val == "{":
            return self.parse_map()
        if kind == "id":
            # soong_config_variable("a", "b") 之类函数调用：整段吞掉，按字面保存
            if self.peek()[1] == "(":
                depth = 0
                parts = [val]
                while self.i < len(self.t):
                    v = self.take()[1]
                    parts.append(str(v))
                    if v == "(":
                        depth += 1
                    elif v == ")":
                        depth -= 1
                        if depth == 0:
                            break
                return "".join(parts)
            # 形如 `foo: bar` 的引用或裸标识符，按字面保存
            if self.peek()[1] == "{":
                self.i += 1
                return {val: self.parse_map()}
            return val
        raise ValueError(f"{self.path}: 意外的值 {val!r}")


def parse_file(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return Parser(f.read(), str(path)).parse_top()


APPEND_KEYS = {
    "srcs", "cflags", "cppflags", "conlyflags", "asflags", "ldflags",
    "include_dirs", "local_include_dirs", "export_include_dirs",
    "generated_headers", "export_generated_headers", "static_libs",
    "whole_static_libs", "shared_libs", "header_libs", "defaults",
    "out", "tools", "libs", "required", "visibility", "export_static_lib_headers",
}


def merge(base, over):
    """Soong 的叠加语义：标量覆盖，列表追加，字典递归。"""
    out = dict(base)
    for k, v in over.items():
        if k in out and isinstance(out[k], list) and isinstance(v, list) and k in APPEND_KEYS:
            out[k] = out[k] + v
        elif k in out and isinstance(out[k], dict) and isinstance(v, dict):
            out[k] = merge(out[k], v)
        else:
            out[k] = v
    return out


def resolve(mod, modules, arch="x86_64", os_name="android", _seen=None):
    """合并 defaults、arch、target，得到最终模块字段。"""
    _seen = _seen or set()
    name = mod.get("name")
    if name in _seen:
        return {}
    _seen.add(name)

    acc = {}
    for d in mod.get("defaults", []) or []:
        dm = modules.get(d)
        if dm:
            acc = merge(acc, resolve(dm, modules, arch, os_name, _seen))
    acc = merge(acc, {k: v for k, v in mod.items() if k != "defaults"})

    for sub in ("arch", "target"):
        sub_map = mod.get(sub) or {}
        if not isinstance(sub_map, dict):
            continue
        if sub == "arch":
            overlays = sub_map.get(arch) or {}
        else:
            # Android 属于 bionic 家族：Soong 在 android 构建里会同时合并
            # target.bionic 的字段（如 libberberis_elf_backed_exec_region 的 srcs）。
            overlays = {}
            for key in ("bionic", os_name):
                part = sub_map.get(key)
                if isinstance(part, dict):
                    overlays = merge(overlays, part)
        if isinstance(overlays, dict):
            acc = merge(acc, overlays)
    return acc


def load_tree(root):
    """扫描 root 下所有 Android.bp，返回 {name: 模块字典}（含 arch/target 原始字段）。"""
    import os

    modules = {}
    for dirpath, _dirs, files in os.walk(root):
        if "Android.bp" not in files:
            continue
        bp = os.path.join(dirpath, "Android.bp")
        try:
            mods = parse_file(bp)
        except Exception as exc:  # noqa: BLE001
            print(f"[warn] 跳过 {bp}: {exc}")
            continue
        for kind, body in mods:
            name = body.get("name")
            if not name:
                continue
            body["_kind"] = kind
            body["_dir"] = dirpath
            body["_bp"] = bp
            modules[name] = body
    return modules

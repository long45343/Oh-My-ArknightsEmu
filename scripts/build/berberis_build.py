#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 libberberis_arm64 从 AOSP Soong 构建搬到 NDK 独立构建（WSL 内运行）。

背景：翻译器原本只能用 `m berberis_all` 在完整 AOSP 树里编译。本脚本复刻它真正
需要的那一小部分 Soong 语义：

  1. 解析 Android.bp，展开 `filegroup`、合并 `defaults`/`arch.x86_64`/`target.android`；
  2. 计算 libberberis_arm64 的静态库闭包；
  3. 按依赖顺序执行 genrule 里的生成器（gen_asm / gen_lir / gen_intrinsics / ...）；
  4. 用 NDK clang 逐个编译源文件，链接成 libberberis_arm64.so。

用法（WSL，root）：
    python3 scripts/build/berberis_build.py all
    python3 scripts/build/berberis_build.py gen     # 只跑生成器
    python3 scripts/build/berberis_build.py cc      # 只编译+链接
    python3 scripts/build/berberis_build.py plan    # 只看闭包

产物：build/berberis/libberberis_arm64.so
"""

import json
import os
import shlex
import shutil
import glob
import subprocess
import tempfile
import sys
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import berberis_bp as bp  # noqa: E402

# 源码与中间产物默认放 WSL 本地盘：/mnt/e 是 9p 文件系统，逐文件编译慢一个数量级。
# 最终 .so 由 berberis_build_wsl.sh 拷回 E 盘。
ROOT = Path(os.environ.get("BERBERIS_ROOT", Path(__file__).resolve().parents[2]))
BUILD = Path(os.environ.get("BERBERIS_BUILD", str(Path(tempfile.gettempdir()) / "bb")))
SRC = Path(os.environ.get("BERBERIS_SRC", BUILD / "src"))
SHIM = Path(os.environ.get("BERBERIS_SHIM", BUILD / "shim"))
AOSP = Path(os.environ.get("BERBERIS_AOSP", BUILD / "aosp"))
OUT = Path(os.environ.get("BERBERIS_OUT", BUILD / "out"))
GEN = OUT / "gen"
OBJ = OUT / "obj"
STUB = OUT / "stub"
def _find_ndk() -> Path:
    for env_key in ("BB_NDK", "ANDROID_NDK_HOME", "ANDROID_NDK_ROOT"):
        val = os.environ.get(env_key)
        if not val:
            continue
        p = Path(val)
        if (p / "toolchains/llvm/prebuilt/linux-x86_64").is_dir():
            return p / "toolchains/llvm/prebuilt/linux-x86_64"
        return p
    for pattern in ("/opt/android-ndk*/toolchains/llvm/prebuilt/linux-x86_64",
                    str(Path.home() / "android-ndk*/toolchains/llvm/prebuilt/linux-x86_64"),
                    "/root/android-ndk*/toolchains/llvm/prebuilt/linux-x86_64"):
        hits = sorted(glob.glob(pattern))
        if hits:
            return Path(hits[-1])
    return Path("/opt/android-ndk/toolchains/llvm/prebuilt/linux-x86_64")


NDK = _find_ndk()
SYSROOT = Path(os.environ.get("BB_SYSROOT", NDK / "sysroot"))
API = "35"
TARGET = f"x86_64-linux-android{API}"
CXX = Path(os.environ.get("BB_CXX", NDK / "bin/clang++"))

ROOT_MODULE = "libberberis_arm64"
ARTIFACT = "libberberis_arm64.so"

# 编译基线。Soong 默认就是关闭异常与 RTTI；-O2 与发布版保持一致，
# 否则测出来的 ns/次 不可比。
BASE_FLAGS = [
    f"--target={TARGET}",
    "-std=c++20",
    "-O2",
    "-fPIC",
    "-fno-exceptions",
    "-fno-rtti",
    # 注意：这份代码没有导出宏，完全依赖默认可见性（加 -fvisibility=hidden 会让
    # runner 找不到 berberis::InitBerberis）。但内联/模板符号必须隐藏，否则动态
    # 符号表会膨胀到 4 MB（发布版只导出 1420 个符号，正是这个原因）。
    "-fvisibility-inlines-hidden",
    "-fno-omit-frame-pointer",
    # 与 AOSP 平台库一致：未初始化栈变量清零。官方发布版正是靠这个掩盖了
    # read_flags_optimizer.cc 里未初始化指针的 UB（我们不用它会随机 abort）。
    "-ftrivial-auto-var-init=zero",
    "-DANDROID",
    "-DBERBERIS_GUEST_LP64=1",
    "-w",  # 先不追警告：目标是先跑通，后续再收紧
    "-I" + str(SHIM),
    "-I" + str(AOSP / "libbase/include"),
    "-I" + str(AOSP / "libprocinfo/include"),
    "-I" + str(AOSP / "native_bridge_support/guest_state/include"),
    "-I" + str(AOSP / "native_bridge_support/android_api/linker/include"),
    "-I" + str(AOSP / "native_bridge_support/guest_state_accessor/include"),
    "-I" + str(AOSP / "bionic/include"),
    "-I" + str(AOSP / "art/openjdkjvmti/include"),
    "-I" + str(AOSP / "lnh/include_jni"),
] + os.environ.get("BB_EXTRA_FLAGS", "").split()


def log(msg):
    print(msg, flush=True)


class Tree:
    def __init__(self):
        self.mods = bp.load_tree(str(SRC))
        self._resolved = {}

    def module(self, name):
        return self.mods.get(name)

    def res(self, name):
        if name not in self._resolved:
            m = self.mods.get(name)
            self._resolved[name] = bp.resolve(m, self.mods) if m else {}
        return self._resolved[name]

    def kind(self, name):
        m = self.mods.get(name)
        return m["_kind"] if m else None

    def dir_of(self, name):
        return Path(self.mods[name]["_dir"])

    def closure(self, root=ROOT_MODULE):
        seen, order = set(), []

        def walk(name):
            if name in seen:
                return
            m = self.mods.get(name)
            if not m:
                return  # 系统库（libz/liblog/...）不参与编译
            seen.add(name)
            order.append(name)
            r = self.res(name)
            for key in ("static_libs", "whole_static_libs", "header_libs"):
                for dep in r.get(key) or []:
                    walk(dep)

        walk(root)
        return order

    def expand_srcs(self, entry, base_dir, depth=0):
        """把 srcs 里的 `:filegroup` / `:genrule` 展开成 [(kind, genrule, path)]。"""
        if depth > 8:
            raise RuntimeError(f"srcs 展开层级过深: {entry}")
        if not entry.startswith(":"):
            return [("file", None, Path(base_dir) / entry)]
        name = entry[1:]
        kind = self.kind(name)
        if kind == "filegroup":
            out = []
            for s in self.mods[name].get("srcs") or []:
                out += self.expand_srcs(s, self.dir_of(name), depth + 1)
            return out
        if kind in ("genrule", "cc_genrule"):
            return [("gen", name, Path(o)) for o in (self.mods[name].get("out") or [])]
        log(f"[warn] srcs 引用未展开: {entry} ({kind})")
        return []


def gen_tool_cmd(tree, tool_name):
    """python_binary_host 工具 → [python3, main.py]，并把 libs 目录塞进 PYTHONPATH。"""
    m = tree.module(tool_name)
    if not m:
        raise RuntimeError(f"找不到生成器工具 {tool_name}")
    main = m.get("main")
    if not main:
        raise RuntimeError(f"{tool_name} 没有 main 字段")
    paths = [str(tree.dir_of(tool_name))]
    for lib in m.get("libs") or []:
        lm = tree.module(lib)
        if lm:
            paths.append(str(tree.dir_of(lib)))
            for sub in lm.get("libs") or []:
                sm = tree.module(sub)
                if sm:
                    paths.append(str(tree.dir_of(sub)))
    return [sys.executable, str(tree.dir_of(tool_name) / main)], paths


def genrules_needed(tree, closure):
    """闭包里声明过的生成头 + 生成源，递归收集 genrule 及其依赖。"""
    needed, order = set(), []

    def add(name, depth=0):
        if name in needed or depth > 8:
            return
        m = tree.module(name)
        if not m or m["_kind"] not in ("genrule", "cc_genrule"):
            return
        needed.add(name)
        # 先生成依赖
        for s in m.get("srcs") or []:
            if s.startswith(":"):
                dep = s[1:]
                add(dep, depth + 1)
                if tree.kind(dep) == "filegroup":
                    for sub in tree.mods[dep].get("srcs") or []:
                        if sub.startswith(":"):
                            add(sub[1:], depth + 1)
        order.append(name)

    for name in closure:
        r = tree.res(name)
        for key in ("generated_headers", "export_generated_headers"):
            for g in r.get(key) or []:
                add(g)
        for s in r.get("srcs") or []:
            if s.startswith(":"):
                dep = s[1:]
                if tree.kind(dep) == "genrule":
                    add(dep)
                elif tree.kind(dep) == "filegroup":
                    for sub in tree.mods[dep].get("srcs") or []:
                        if sub.startswith(":") and tree.kind(sub[1:]) == "genrule":
                            add(sub[1:])
    return order


def run_genrules(tree, rule_names):
    GEN.mkdir(parents=True, exist_ok=True)
    for name in rule_names:
        m = tree.mods[name]
        r = tree.res(name)
        outs = r.get("out") or m.get("out") or []
        cwd = GEN / name
        cwd.mkdir(parents=True, exist_ok=True)
        out_paths = []
        for o in outs:
            p = cwd / o
            p.parent.mkdir(parents=True, exist_ok=True)
            out_paths.append(p)
        # 输入：srcs 展开成真实文件；生成源的 genrule 依赖应已先跑
        in_paths = []
        for s in m.get("srcs") or []:
            for kind, gen, path in tree.expand_srcs(s, tree.dir_of(name)):
                if kind == "file":
                    in_paths.append(path)
                else:
                    in_paths.append(GEN / gen / path)
        tools = []
        py_paths = []
        tools_decl = r.get("tools") or m.get("tools") or []
        skipped = False
        for t in tools_decl:
            tm = tree.module(t)
            if tm is not None and not tm.get("main") and tm.get("_kind") == "cc_binary_host":
                log(f"[skip] {name}: 生成器 {t} 是 C++ host 程序（本目标用不到，先跳过）")
                skipped = True
                break
            cmd, paths = gen_tool_cmd(tree, t)
            tools.append(cmd)
            py_paths += paths
        if skipped:
            continue
        cmd_tmpl = r.get("cmd") or m.get("cmd")
        if not cmd_tmpl:
            raise RuntimeError(f"{name} 缺 cmd")
        cmd = cmd_tmpl
        for t, c in zip(tools_decl, tools):
            cmd = cmd.replace(f"$(location {t})", " ".join(shlex.quote(x) for x in c))
        cmd = cmd.replace("$(out)", " ".join(shlex.quote(str(p)) for p in out_paths))
        cmd = cmd.replace("$(in)", " ".join(shlex.quote(str(p)) for p in in_paths))
        env = dict(os.environ)
        if py_paths:
            env["PYTHONPATH"] = ":".join(py_paths + ([env["PYTHONPATH"]] if env.get("PYTHONPATH") else []))
        log(f"[gen] {name}")
        proc = subprocess.run(cmd, shell=True, cwd=cwd, env=env, capture_output=True, text=True)
        if proc.returncode != 0:
            log(proc.stdout[-2000:])
            log(proc.stderr[-2000:])
            raise SystemExit(f"生成器失败: {name}")
        missing = [str(p) for p in out_paths if not p.exists()]
        if missing:
            raise SystemExit(f"{name} 未产出: {missing}")


def include_dirs(tree, closure, gen_dirs):
    dirs = []
    for name in closure:
        r = tree.res(name)
        base = tree.dir_of(name)
        for key in ("include_dirs", "local_include_dirs", "export_include_dirs"):
            for d in r.get(key) or []:
                p = (base / d).resolve()
                if p.is_dir() and p not in dirs:
                    dirs.append(p)
    dirs += [p for p in gen_dirs if p not in dirs]
    # Soong 里每个模块只看见自己的 local/export 目录。这里放宽到「每个模块的根目录」：
    # 足以找到 kernel_api/arm64/guest_types.h 这类相对包含，又不会像叶子目录那样
    # 用 limits.h/string.h 挡住系统头（踩过）。
    for name, mod in tree.mods.items():
        parts = Path(mod["_dir"]).parts
        if "tests" in parts or "__pycache__" in parts:
            continue
        cand = Path(mod["_dir"]).resolve()
        if cand not in dirs:
            dirs.append(cand)
    return dirs


def collect_sources(tree, closure):
    files = []
    for name in closure:
        r = tree.res(name)
        base = tree.dir_of(name)
        for s in r.get("srcs") or []:
            for kind, gen, path in tree.expand_srcs(s, base):
                if path.suffix in (".cc", ".c", ".S"):
                    files.append((name, kind, gen, path))
    return files


def compile_object(tree, module, kind, gen, src, incs, flags_by_module):
    if kind == "file":
        real = src
    else:
        real = GEN / gen / src
    # 对象名必须带相对路径：kernel_api/open_emulation.cc 与
    # kernel_api/arm64/open_emulation.cc 同名，只用 basename 会互相覆盖，
    # 结果就是某个 TU 静默丢失、链接时缺符号。
    try:
        rel = real.resolve().relative_to(SRC.resolve())
    except ValueError:
        rel = Path(gen) / src.name if gen else Path(src.name)
    tag = f"{module}__{rel.as_posix().replace('/', '_')}"
    obj = OBJ / f"{tag}.o"
    if not real.exists():
        return (False, f"缺源文件 {real}")
    cmd = [str(CXX)] + BASE_FLAGS + flags_by_module.get(module, []) + [f"-I{d}" for d in incs]
    cmd += ["-c", str(real), "-o", str(obj)]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0 and "bug report" in proc.stderr:
        # clang 19 在 -O2 下对个别文件会内部错误（ICE），降一级优化作为兜底，
        # 并在日志里留痕，避免以后误以为这些文件也是 -O2。
        log(f"[warn] {real.name}: clang ICE @ -O2，改用 -O1 重试")
        cmd = [c if c != "-O2" else "-O1" for c in cmd]
        proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        return (False, f"{real}\n{proc.stderr[:4000]}")
    return (True, str(obj))


def build_stub_lib():
    STUB.mkdir(parents=True, exist_ok=True)
    out = STUB / "libdl_android.so"
    cmd = [
        str(CXX), *BASE_FLAGS, "-shared", "-o", str(out),
        str(SHIM / "dl_android_stub.cc"), "-Wl,-soname,libdl_android.so",
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        log(proc.stderr[-3000:])
        raise SystemExit("libdl_android 桩编译失败")
    return out


def link(objs):
    out = OUT / ARTIFACT
    syslib = SYSROOT / f"usr/lib/{TARGET}"
    cmd = [
        str(CXX), "-shared", "-o", str(out),
        *map(str, objs),
        "-Wl,-soname," + ARTIFACT,
        "-Wl,--allow-shlib-undefined",
        "-L" + str(STUB),
        "-l:libdl_android.so",
        "-L" + str(syslib),
        "-llog", "-landroid", "-lz", "-lc++_shared", "-lm", "-ldl", "-lc",
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        log(proc.stderr[-6000:])
        raise SystemExit("链接失败")
    return out


def main(argv):
    sub = argv[1] if len(argv) > 1 else "all"
    tree = Tree()
    closure = tree.closure()
    rules = genrules_needed(tree, closure)
    gen_dirs = [GEN / r for r in rules]
    incs = include_dirs(tree, closure, gen_dirs)
    srcs = collect_sources(tree, closure)

    if sub == "plan":
        log(f"闭包模块 {len(closure)} 个")
        log("生成规则 " + str(len(rules)) + " 条: " + ", ".join(rules))
        log(f"源文件 {len(srcs)} 个，头文件目录 {len(incs)} 个")
        for name in closure:
            r = tree.res(name)
            n = sum(1 for s in r.get("srcs") or []
                    for (fix, gen, path) in tree.expand_srcs(s, tree.dir_of(name))
                    if path.suffix in (".cc", ".c", ".S"))
            log(f"  {name:<46} {n:>3} 源文件")
        return 0

    if sub in ("gen", "all"):
        run_genrules(tree, rules)

    if sub == "only":
        # 只编一个文件，用于拿完整报错（脚本默认只截前 4000 字符）
        pat = argv[2]
        flags_by_module = {n: tree.res(n).get("cflags") or [] for n in closure}
        for (m, k, g, src) in srcs:
            if pat not in str(src).replace("\\", "/"):
                continue
            real = src if k == "file" else GEN / g / src
            cmd = [str(CXX)] + BASE_FLAGS + flags_by_module.get(m, []) + [f"-I{d}" for d in incs]
            cmd += ["-c", str(real), "-o", str(OUT / "only.o")]
            proc = subprocess.run(cmd, capture_output=True, text=True)
            print("rc=", proc.returncode)
            print(proc.stderr)
            return 0
        print("没有匹配的文件")
        return 1

    if sub in ("cc", "all"):
        flags_by_module = {n: tree.res(n).get("cflags") or [] for n in closure}
        if OBJ.exists():
            shutil.rmtree(OBJ)
        OBJ.mkdir(parents=True, exist_ok=True)
        log(f"编译 {len(srcs)} 个源文件（{os.cpu_count()} 线程）")
        objs, fails = [], []
        with ThreadPoolExecutor(max_workers=max(1, (os.cpu_count() or 4))) as pool:
            futs = [pool.submit(compile_object, tree, m, k, g, s, incs, flags_by_module)
                    for (m, k, g, s) in srcs]
            for f in futs:
                ok, info = f.result()
                (objs.append(info) if ok else fails.append(info))
        if fails:
            log(f"[失败] {len(fails)} 个")
            for f in fails[:6]:
                log(f)
            return 1
        # 兼容层源码
        extra = [SHIM / "zip_stub.cc", SHIM / "libbase_shim.cc"]
        for src in extra:
            obj = OBJ / (src.name + ".o")
            proc = subprocess.run([str(CXX), *BASE_FLAGS, *map(str, incs and [f"-I{d}" for d in incs]),
                                   "-c", str(src), "-o", str(obj)], capture_output=True, text=True)
            if proc.returncode != 0:
                log(proc.stderr[-3000:])
                return 1
            objs.append(str(obj))
        log(f"编译完成：{len(objs)} 个目标文件（链接交给 scripts/build/berberis_link.sh）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))

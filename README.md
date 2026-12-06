# Oh-My-ArknightsEmu

基于 **Windows 11 + WHPX + crosvm + gfxstream + ANGLE (Vulkan) + DigitalisX64** 的开源安卓模拟器，无需自签内核驱动，目标是在 Windows 上流畅运行纯 ARM64 手游（如《明日方舟》）。

- 进度与实测帧率：[PROGRESS.md](PROGRESS.md)
- 技术原理、镜像处理与坑位表：[docs/ARCHITECTURE_AND_GUIDE.md](docs/ARCHITECTURE_AND_GUIDE.md)
- [English](#english)

## 当前状态（实话实说）

- **已验证通过**：干净克隆下编译 `gfxstream_backend.dll` 与 `crosvm.exe` 一次通过（Rust Release 0 告警）；`net_util`（7/7）与 `win_audio`（36/36）单元测试通过；整理前的实机 4 核战斗采样 A17 达 **57.51 FPS**、crDroid 13.1 达 **55.53 FPS**。
- **整理后暂未测试**：为开源去掉本机硬编码路径和个人文件后，以下内容目前**仅过了语法/补丁检查，均暂未在实机或空环境重跑验证**：
  - `scripts/build/fetch-berberis-deps.sh` 及 WSL 编译 `libberberis_arm64.so` 的脚本；
  - `scripts/image/` 下所有镜像拆包、部署与厂商打补丁脚本；
  - `scripts/launch/launch-a17.ps1`，以及新版 `crosvm.exe` + `gfxstream_backend.dll` 的真机开机/游戏回归；
  - `crDroid 13.1` 尚未移植 A17 的 `glUnmapBuffer` 跳过补丁（高压波次掉帧仍未优化）。

## 为什么 `guest/`、`src/aosp-extra/` 和 `src/digitalis/` 没有直接入库

- **`guest/`**：40 GiB+ 系统镜像和本地用户数据，已在 `.gitignore` 整目录排除。
- **`src/aosp-extra/` 与 `src/digitalis/`**：里面套了 12 个独立 `.git` 子仓库外加跨目录 Linux 软链，直接提交会变成坏掉的 gitlink 且在 Windows 检出异常。需要重编 ARM64 转译器时，运行 [fetch-berberis-deps.sh](scripts/build/fetch-berberis-deps.sh) 按锁定版本克隆并自动打上本地补丁（[0016](patches/0016-digitalis-build-glue.diff) / [0018](patches/0018-digitalis-optimizations.diff)）。

## 快速构建与启动

前置：Windows 11（开启 WHPX）、MSVC + WinSDK、LLVM（`clang-cl` / `lld-link` / `llvm-lib`）、CMake、Ninja、`protoc`、Rust（工具放在 `PATH` 或 `toolchain/`）；镜像处理需 WSL2。

```bash
source scripts/env.sh
bash scripts/build/build-gfxstream.sh -j 12
bash scripts/build/build-crosvm.sh
```

运行前把配套的 `libEGL.dll`、`libGLESv2.dll`（带 Vulkan 后端的模拟器版 ANGLE）、`d3dcompiler_47.dll`、`vulkan-1.dll`、`libslirp-0.dll` 放到 `build/crosvm-target/release/` 同级目录，镜像放到 `guest/crdroid13/` 或 `guest/android17/` 后启动：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/launch/launch-crdroid13.ps1
# 安全关机（勿强杀进程）
adb connect 127.0.0.1:6520
adb -s 127.0.0.1:6520 shell setprop sys.powerctl shutdown
```

## 目录说明

- `src/crosvm/`、`src/aosp/`、`src/berberis-shim/`、`src/ref-gfxstream-win/`：模拟器与图形渲染主机源码
- `patches/`：`0001`–`0018` 补丁集（含 DigitalisX64 本地修改）
- `scripts/`：`env.sh`、`build/`（构建与依赖拉取）、`image/`（镜像拆包/补丁）、`launch/`（Windows 启动）
- `docs/`：架构与排障手册、第三方组件许可证说明

## 开源协议

本项目整体按 **GNU GPLv3** 发布（见 [LICENSE](LICENSE)）；内置及外部拉取的第三方开源组件保留各自兼容 GPLv3 的原始许可，详情见 [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md)。

---

<a id="english"></a>

## English

**Oh-My-ArknightsEmu** is an open-source Windows 11 Android emulator built on **WHPX + crosvm + gfxstream + ANGLE (Vulkan) + DigitalisX64**, aiming for playable pure-ARM64 gaming (*Arknights* benchmarked) without custom Windows kernel drivers. See [PROGRESS.md](PROGRESS.md) for benchmark numbers and [docs/ARCHITECTURE_AND_GUIDE.md](docs/ARCHITECTURE_AND_GUIDE.md) for engineering notes.

- **Status (Verified vs Untested)**: Clean-clone builds of `gfxstream_backend.dll` and `crosvm.exe` pass with 0 Rust warnings, and `net_util` (7/7) / `win_audio` (36/36) unit tests pass. However, after path generalization for open-source release, `fetch-berberis-deps.sh` + WSL Berberis builds, `scripts/image/*`, `launch-a17.ps1`, and live boot/gaming regression on the newly built binaries are **not yet tested** (syntax/patch-checked only). `crDroid 13.1` also still lacks A17's `glUnmapBuffer` bypass patch.
- **Excluded Directories**: `guest/` (40 GiB+ images/local data) is gitignored. `src/aosp-extra/` and `src/digitalis/` contain 12 nested `.git` repos and Linux symlinks that break direct root commits and Windows checkouts; run [`scripts/build/fetch-berberis-deps.sh`](scripts/build/fetch-berberis-deps.sh) to clone pinned commits and apply patches `0016` / `0018`.
- **Build & Launch**:
  ```bash
  source scripts/env.sh && bash scripts/build/build-gfxstream.sh -j 12 && bash scripts/build/build-crosvm.sh
  ```
  Place `libEGL.dll`, Vulkan-capable emulator `libGLESv2.dll`, `d3dcompiler_47.dll`, `vulkan-1.dll`, and `libslirp-0.dll` next to `build/crosvm-target/release/crosvm.exe`, stage guest files in `guest/crdroid13/`, and run `scripts/launch/launch-crdroid13.ps1`.
- **License**: **GNU GPLv3** ([LICENSE](LICENSE)); third-party upstream notices are in [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md).

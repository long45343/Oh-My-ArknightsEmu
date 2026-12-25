# Oh-My-ArknightsEmu

基于 **Windows 11 + WHPX + crosvm + gfxstream + ANGLE (Vulkan) + DigitalisX64** 的开源安卓模拟器，无需自签内核驱动，目标是在 Windows 上流畅运行纯 ARM64 手游（如《明日方舟》）。

- 最新整合包下载：[Release v0.5.5](https://github.com/long45343/Oh-My-ArknightsEmu/releases/tag/v0.5.5)
- 进度与实测帧率：[PROGRESS.md](PROGRESS.md)
- 技术原理、镜像处理与坑位表：[docs/ARCHITECTURE_AND_GUIDE.md](docs/ARCHITECTURE_AND_GUIDE.md)
- [English](#english)

## 当前状态

- **已完成并验证**：
  - **Stage 0–4 底层引擎**：干净克隆下编译 `gfxstream_backend.dll` 与 `crosvm.exe` 一次通过（Rust Release 0 告警）；`net_util`（7/7）与 `win_audio`（36/36）单元测试通过；实机 4 核战斗采样 A17 达 **57.51 FPS**、crDroid 13.1 达 **55.53 FPS**。
  - **Stage 5 产品层（M5.1–M5.5 / `v0.5.5`）**：原生 Win11 Flutter 桌面启动器（零浏览器内核、云母外观、`WS_CHILD` 零拷贝嵌入、锁纵横比丝滑缩放）、MAA 1–2 ms SHM 截图增强 + 命名管道触控增强 + `MuMuManager.exe` 兼容层、键位映射引擎 + XInput 手柄 + 可视化键位编辑器 + 穿透式 HUD（`F1` 切换）、Windows Media Foundation 硬件 H.264 录屏与共享内存截屏、安全关机落盘、`flutter analyze` 0 告警 / `flutter test` 4/4 通过，已在实机 crDroid 13.1 完成验证并发布便携整合包。
- **已知限制 / 暂未在空环境复测**：
  - `scripts/build/fetch-berberis-deps.sh` 及 WSL 编译 `libberberis_arm64.so` 的脚本、`scripts/image/` 镜像处理脚本与 `scripts/launch/launch-a17.ps1` 在开源通用化后暂未在空环境重跑；
  - `crDroid 13.1` 尚未移植 A17 的 `glUnmapBuffer` 跳过补丁（高压波次掉帧仍未优化）；
  - 多开管理器 UI 尚未实现（底层已按 `LAE_INSTANCE_ID` 完成端口、命名管道与共享内存隔离预留）；
  - 整合包内 `bin/r8Brain.dll` 当前暂依赖 Debug CRT（`ucrtbased.dll` / `vcruntime140d.dll`），后续计划重编为纯 Release。

## 快速使用与构建

### 直接游玩（推荐）

前往 [Release v0.5.5](https://github.com/long45343/Oh-My-ArknightsEmu/releases/tag/v0.5.5) 下载整合包 `Oh-My-ArknightsEmu-crDroid13-v0.5.5.7z`。在 Windows 11 中开启「**Windows 虚拟机监控程序平台（WHPX）**」并重启后，解压直接双击 `Oh-My-ArknightsEmu.exe` 即可；MAA 端可从模拟器「设置 → MAA 联动」一键复制兼容路径。

### 从源码构建

前置：Windows 11（开启 WHPX）、MSVC + WinSDK、LLVM（`clang-cl` / `lld-link` / `llvm-lib`）、CMake、Ninja、`protoc`、Rust、Flutter Windows SDK（工具放在 `PATH` 或 `toolchain/`）；镜像处理需 WSL2。

```bash
source scripts/env.sh
bash scripts/build/build-gfxstream.sh -j 12
bash scripts/build/build-crosvm.sh
bash scripts/build/build-maa-ipc.sh
bash scripts/build/build-ui.sh
```

运行前把配套的 `libEGL.dll`、`libGLESv2.dll`（带 Vulkan 后端的模拟器版 ANGLE）、`d3dcompiler_47.dll`、`vulkan-1.dll`、`libslirp-0.dll` 放到 `build/crosvm-target/release/` 同级目录，镜像放到 `guest/crdroid13/` 或 `guest/android17/` 后，可直接启动 GUI（`ui/build/windows/x64/runner/Release/lae_ui.exe`）或 CLI：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/launch/launch-crdroid13.ps1
```

打包便携整合包（可选 `-IncludeImages` 与 `-CreateArchive`）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build/package-release.ps1 -Version 0.5.5 -IncludeImages -CreateArchive
```

## 目录说明

- `src/crosvm/`、`src/aosp/`、`src/berberis-shim/`、`src/ref-gfxstream-win/`：模拟器与图形渲染主机源码
- `src/maa-ipc/`：MuMu12 兼容 `external_renderer_ipc.dll`、`MuMuManager.exe` 与共享内存协议头
- `ui/`：原生 Win11 Flutter 桌面启动器（含键位编辑器、HUD 悬浮层与 Media Foundation 录屏）
- `profiles/`：默认键位映射预设（如 `arknights.json`）
- `patches/`：`0001`–`0018` 补丁集（含 DigitalisX64 本地修改）
- `scripts/`：`env.sh`、`build/`（构建、依赖拉取与发行打包）、`image/`（镜像拆包/补丁）、`launch/`（Windows 启动）
- `docs/`：架构与排障手册、第三方组件许可证说明、便携版使用说明（`release-readme-zh.txt`）

## 开源协议

本项目整体按 **GNU GPLv3** 发布（见 [LICENSE](LICENSE)）；内置及外部拉取的第三方开源组件保留各自兼容 GPLv3 的原始许可，详情见 [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md)。

---

<a id="english"></a>

## English

**Oh-My-ArknightsEmu** is an open-source Windows 11 Android emulator built on **WHPX + crosvm + gfxstream + ANGLE (Vulkan) + DigitalisX64**, aiming for playable pure-ARM64 gaming (*Arknights* benchmarked) without custom Windows kernel drivers. Download the ready-to-run bundle from [Release v0.5.5](https://github.com/long45343/Oh-My-ArknightsEmu/releases/tag/v0.5.5), or check [PROGRESS.md](PROGRESS.md) and [docs/ARCHITECTURE_AND_GUIDE.md](docs/ARCHITECTURE_AND_GUIDE.md) for benchmarks and engineering notes.

- **Status**:
  - **Engine (Stage 0–4)**: Clean-clone builds of `gfxstream_backend.dll` and `crosvm.exe` pass with 0 Rust warnings, `net_util` (7/7) and `win_audio` (36/36) unit tests pass; pre-cleanup 4-core *Arknights* combat benchmarks reached **57.51 FPS** (A17) and **55.53 FPS** (crDroid 13.1).
  - **Product Shell (Stage 5, M5.1–M5.5 / `v0.5.5`)**: Completed and verified on crDroid 13.1 — native Win11 Flutter desktop shell (zero browser engine, Mica styling, `WS_CHILD` zero-copy embedding, aspect-locked smooth resizing), MAA 1–2 ms SHM screencap + Named Pipe touch enhancement + `MuMuManager.exe` shim, keymap engine + XInput gamepad + drag-and-drop Keymap Editor + click-through HUD (`F1` toggle), Media Foundation hardware H.264 MP4 recorder & PNG screenshots, clean ACPI S5 shutdown (`flutter analyze` 0 issues, `flutter test` 4/4 passed).
  - **Known Limitations / Untested in Clean Env**: `fetch-berberis-deps.sh` + WSL Berberis builds, `scripts/image/*`, and `launch-a17.ps1` have not yet been re-run in a clean environment after path generalization; `crDroid 13.1` lacks A17's `glUnmapBuffer` bypass patch; multi-instance manager UI is not yet implemented (instance-ID isolation is already reserved underneath); `bin/r8Brain.dll` currently depends on Debug CRT DLLs (`ucrtbased.dll` / `vcruntime140d.dll`) and is planned to be rebuilt as pure Release.
- **Quick Start & Build**:
  - **Play**: Enable **Windows Hypervisor Platform (WHPX)** on Windows 11 and reboot, extract `Oh-My-ArknightsEmu-crDroid13-v0.5.5.7z` from [Release v0.5.5](https://github.com/long45343/Oh-My-ArknightsEmu/releases/tag/v0.5.5), and double-click `Oh-My-ArknightsEmu.exe`.
  - **Build from Source**:
    ```bash
    source scripts/env.sh && bash scripts/build/build-gfxstream.sh -j 12 && bash scripts/build/build-crosvm.sh && bash scripts/build/build-maa-ipc.sh && bash scripts/build/build-ui.sh
    ```
    Place `libEGL.dll`, Vulkan-capable emulator `libGLESv2.dll`, `d3dcompiler_47.dll`, `vulkan-1.dll`, and `libslirp-0.dll` next to `build/crosvm-target/release/crosvm.exe`, stage guest files in `guest/crdroid13/` or `guest/android17/`, and run `ui/build/windows/x64/runner/Release/lae_ui.exe` or `scripts/launch/launch-crdroid13.ps1`. Package a portable bundle with `scripts/build/package-release.ps1 -Version 0.5.5 -IncludeImages -CreateArchive`.
- **Layout**: `src/` (host VMM, gfxstream, shim & reference), `src/maa-ipc/` (MuMu12 IPC DLL & shim), `ui/` (Win11 Flutter shell), `profiles/` (default keymaps), `patches/` (`0001`–`0018`), `scripts/` (`env.sh`, `build/`, `image/`, `launch/`), `docs/` (architecture guide, third-party notices, Chinese release README).
- **License**: **GNU GPLv3** ([LICENSE](LICENSE)); third-party upstream notices are in [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md).

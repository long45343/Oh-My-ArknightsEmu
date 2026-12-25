# 项目进度与实测汇总（PROGRESS）

**最后更新**：2026-12-26（已发布 [v0.5.5](https://github.com/long45343/Oh-My-ArknightsEmu/releases/tag/v0.5.5)）  
**测试说明**：表内 Stage 0–4 实机帧率/耗时数据采自开源整理前的真实桌面游玩与无头验证；Stage 5（`M5.1`–`M5.5`）已在实机 crDroid 13.1 完成启动器界面、MAA 截图/触控增强、键位编辑器、HUD 悬浮层、Media Foundation 硬件录屏与便携整合包 dry-run / 压缩包完整性校验；`fetch-berberis-deps.sh`、`scripts/image/*` 与 `launch-a17.ps1` 在开源通用化后暂未在空环境重跑。

---

## 1. 阶段总览（Stage 0–5）

| 阶段 | 验收标准 | 状态 | 验证情况 |
|---|---|---|---|
| **Stage 0–1** | `crosvm + WHPX` 启动到用户态并挂载 virtio 设备 | **通过** | Alpine Linux（`4.5 MB` initramfs）输出 `STAGE1_READY`；确认 Windows 2D `Scanout::flush()` 直接返回 `ErrUnspec`，图形必须走 `gfxstream`。 |
| **Stage 2** | Windows 上 `gfxstream` Vulkan 与显示通路打通 | **通过** | 修复缺失 `vulkan_display` 引起的 `create_surface` 三方死锁、ANGLE Vulkan 后端（`#version 310 es`）与 Vulkan 1.4 白名单 `0012`；`vkmark` `5004`，`4096/4096` 离屏回读精确一致。 |
| **Stage 3** | Android 正常进桌面、TCP ADB 与硬件 GLES/Vulkan | **全线通过** | A13 (`16833088`)、A15 (`12505007`)、A16 (`14421689`)、A17 (`16968706`) 与 crDroid 13.1 (`v13.1-20261202` Tablet) 均完成桌面、网络 `eth0`、ADB 与 ACPI S5 优雅关机。 |
| **Stage 4** | 纯 ARM64 3D 手游实际流畅可玩 | **A17 + crDroid 13.1 通过** | 4 物理核绑核 + DigitalisX64 下：《明日方舟》纯战斗（14-21） A17 达 **57.51 FPS（锁60 95.4%）**，crDroid 13.1 达 **55.53 FPS（锁60 92.3%）**，音频 0 断音。 |
| **Stage 5** | 产品化层（按键映射、手柄、UI 启动器、录屏、MAA 截图/触控增强） | **已完成（M5.1–M5.5 / v0.5.5）** | 原生 Win11 Flutter 桌面启动器、MAA 1–2 ms SHM 截图 + Pipe 触控增强、可视化键位编辑器 + HUD + XInput 手柄、MF 硬件 H.264 录屏及便携整合包已发布 [v0.5.5](https://github.com/long45343/Oh-My-ArknightsEmu/releases/tag/v0.5.5)（多开管理 UI 延后，底层实例隔离已预留）。 |

---

## 2. 各 Android 镜像与转译路线状态

| 镜像路线 | ARM64 转译器 | Stage 3 | Stage 4 | 现状 |
|---|---|---|---|---|
| **Android 17 (`16968706` Cuttlefish)** | **DigitalisX64**（开源 Berberis 分支 + `0016`/`0018`） | 通过 | **通过** | 调优最高基线；含 Phase 6（`glGenBuffers` 池 + `AddressSpaceStream` 合并 + `glUnmapBuffer` 跳过 + `HostConnection::connect` ASG 强制路由 + T4 帧节奏）。 |
| **crDroid 13.1 (`v13.1-20261202` / Android 17 Tablet)** | **DigitalisX64** | 通过 | **通过** | 冷启动 `22.5s`，已修 Sensors/Audio 蓝牙 VINTF 阻塞与 Settings 崩溃；含 Phase 6 + ASG 路由 + T4（`glUnmapBuffer` 跳过补丁**暂未移植测试**）。 |
| Android 13 (`16833088`) | `houdini 13 v16` | 通过 | 参考通过 | 历史实测 58–59 FPS，因使用闭源 `houdini` 仅作历史对照。 |
| Android 15 (`12505007`) | `houdini 15` | 通过 | 卡死 | 进游戏登录在 `libhoudini.so` (`0x63ebc7..0x63ec2b`) 4 槽自旋环活锁。 |
| Android 16 (`14421689`) | `libndk_translation` | 通过 | 过慢 | 可启动 ARM64 应用但 JIT 吞吐不足，且不可再分发。 |

---

## 3. 核心优化与实测数据

### 3.1 关键底层修复清单

1. **Hyper-V 200 MHz LAPIC 时钟与真物理核拓扑 (`crosvm`)**
   - 将 WHPX LAPIC 频率由猜值 `100_000_000` Hz 改为实测 **`200_000_000` Hz**（`200.0182 MHz`）并补齐 `Hv#1` / `HV_MSR_HYPERCALL_AVAILABLE`，消除 Linux 6.12 PIT 回退引起的 4 ms 帧时间锯齿（稳态收紧至 `P10=16.57 ~ P90=16.76 ms`）。
   - 支持 AMD `0x8000_001E` `--no-smt` 扩展拓扑，默认 4 物理核绑核（`0=0:1=2:2=4:3=6` + `mitigations=off`）。
2. **Windows 音频防断续 (`win_audio` + `virtio-snd`)**
   - `DeviceRendererWrapper::commit()` 改为 `while let` 循环排空（解决 10 ms 引擎 tick 与 Guest 21.33 ms period 不匹配导致的 ~12 次/s XRUN），并在 `SET_PARAMS` 失效端点缓存，配合 `patches/0017` 上报 `VIRTIO_SND_EVT_PCM_PERIOD_ELAPSED`。
   - `cargo test -p win_audio --lib` **36 passed, 0 failed**（12 ignored）；120 秒战斗音频事件增量全 `0`。
3. **DigitalisX64 JIT 本地优化（`patches/0016` + `patches/0018`）**
   - 新增 `OptimizeTbi` 剔除冗余 Top-Byte-Ignore 移位、按页跟踪 TBI、Two-Gear 异步重译（`kDefaultGearUpMinInsns`）、IBC epoch 失效控制、叶子调用内联以及 `read_flags_optimizer` 未初始化指针与传递拷贝 UB 修复。
4. **SurfaceFlinger 同步（T4）与 Guest 图形批处理（Phase 6）**
   - `ro.surface_flinger.running_without_sync_framework=false`，移除 `latch_unsignaled` / `disable_backpressure`。
   - 宿主默认关闭 `ANDROID_EMU_sync_buffer_data`，`glFlushMappedBufferRangeAEMU` 走单次 `glBufferSubData`；A17 Guest 补齐 `glUnmapBufferAEMU` `GL_MAP_FLUSH_EXPLICIT_BIT` 判定消除 `476–829 MB/s` 冗余上传；Phase 6 实现 `AddressSpaceStream` 992 KiB 写合并、`glGenBuffers` 64-ID 池及 `HostConnection::connect` ASG 强制路由（战斗 `virtio25-control` 中断由 `3,989.5/s` 降至 `449.8–475.1/s`）。
5. **SLIRP 大帧提速（`MTU=16000`）与着色器持久化缓存**
   - `SLIRP_MTU=16000`、`4 MiB` 缓冲、非阻塞 `WSAPoll(..., 0)` + `WaitForMultipleObjects` 快路径与复用 `tx_buf`；`cargo test -p net_util --features slirp --lib` **7 passed, 0 failed**；64 MiB `adb push` 由 ~4.37 MB/s 提至 **`1136.9 MB/s`**（`adb pull` **`137.8 MB/s`**）。
   - `ShaderCache.cpp` 实现 `GFXSCA01` 磁盘缓存（`16384` 条 / `128 MiB`）、`RenderThread` `kStreamBufferSize=1 MiB`、`GFXSTREAM_ASG_BUFFER_MB=4`。
   - 最新开源清理已将 Rust Release 编译告警（`handler.rs` `poll_sockets` 与 `gpu_display` 告警）**清零**，并通过 `.clonetest` 纯净克隆全量编译。

### 3.2 120 秒战斗实测对比（《明日方舟》，4 vCPU 绑核，整理前采自真机）

| 版本与配置 | 20–120s 均帧 (锁60) | 纯战斗均帧 (锁60) | 最重 20s 窗口 | Max 帧耗时 | 宿主 CPU / 内存 | 备注 |
|---|---|---|---|---|---|---|
| **A17 + DigitalisX64**（12-01 Phase 6 前） | **56.24 FPS** (`95.3%`) | — | 70–110s: **52.63 FPS** (`91.7%`) | — | ~1.58 核 | `logs/a17_perf120_20261201_233433`，音频 0 XRUN |
| **A17 + DigitalisX64**（Phase 6 全量基线） | — | **57.51 FPS** (`95.4%`) | **51.30 FPS** (`83.4%`) | **67.00 ms** | `189.66s` | `virtio25-control 475.1/s`，`UnityGfxDeviceW sys=2.67s` |
| **crDroid 13.1**（`194033` 初始） | **53.42 FPS** (`89.0%`) | **54.68 FPS** (`91.5%`) | **47.64 FPS** (`75.2%`) | `166.67 ms` | `253.06s` / `16049.6 MiB` | 未打 Phase 6 / T4 / ASG 前 |
| **crDroid 13.1**（`205855` +Phase 6 & T4） | **54.82 FPS** (`93.9%`) | **55.62 FPS** (`93.9%`) | **49.79 FPS** (`82.4%`) | `533.23 ms` (`216.67 ms` 战内) | `223.64s` / `9516.5 MiB` | 音频事件增量全 `0` |
| **crDroid 13.1**（`223617` +Phase 6, T4 & ASG） | **55.05 FPS** (`92.8%`) | **55.53 FPS** (`92.3%`) | **45.39 FPS** (`71.1%`) | **76.90 ms** | `207.31s` / `8628.3 MiB` | `virtio25-control 449.8/s`；高峰波次因未移植 `glUnmapBuffer` 跳过补丁 `GfxU` 达 `420–470 ms/s` |

### 3.3 Stage 5 产品化里程碑明细（M5.1–M5.5）

| 里程碑 | 提交 | 核心交付 | 验证情况 |
|---|---|---|---|
| **M5.1** | `cdd46ed` | `gfxstream` 按需双缓冲命名共享内存（`Local\lae-fb-<id>`）+ 静态链接 `/MT` 的 `external_renderer_ipc.dll` | MAA 截图增强实测 1–2 ms，窗口最小化仍可用 |
| **M5.2** | `fe766d8` | `crosvm` 控制命名管道（`\\.\pipe\lae-ctrl-<id>`）、`WS_CHILD` 嵌入（`LAE_PARENT_HWND`/`LAE_CHILD_RECT`）、MAA 触控增强 + `MuMuManager.exe`（`6.3.2.0`）、嵌入态 ACPI S5 关机 | MAA 触控增强与嵌入态安全关机实测通过 |
| **M5.3** | `e69b23b` | `crosvm` 按键映射引擎与 XInput 手柄后端（`keymap_engine.rs`、`gamepad_xinput.rs`） | 后端实现完成，实时可视化调优合入 M5.5 |
| **M5.4** | `14e5a4e` | 原生 Win11 Flutter 桌面启动器（零浏览器内核、云母主题、`WM_SIZING` 锁纵横比 + `WM_ENTERSIZEMOVE` 转发、`postedFrameSeq` 快速开机、`offline` ADB 自动恢复、`os error 1450` 自动重试） | 实机验收通过，拖动缩放丝滑 |
| **M5.5** | `5bf8e96` | 可视化拖拽键位编辑器（30fps 三缓冲 SHM `PixelBufferTexture`）、穿透式 HUD（`F1` 开关）、Media Foundation 硬件 H.264 MP4 录屏、键盘焦点转发与 Alt-Tab 释放、便携模式与 `package-release.ps1` | `flutter analyze` 0 告警、`flutter test` 4/4 通过，发布 `v0.5.5` 整合包（SHA-256 校验通过） |

---

## 4. 未决项与限制

1. **开源重构后暂未在空环境复测的环节**：`fetch-berberis-deps.sh` 外网全量拉取、`scripts/image/*` 改造后对真实镜像重打包与 `launch-a17.ps1` 尚未在空环境重跑（详见 [README.md](README.md)）。
2. **crDroid 13.1 缺失 `glUnmapBuffer` 跳过补丁**：当前暂未移植验证，重压波次仍有较高 GPU 上传开销。
3. **单核 JIT 算力天花板**：峰值波次 `UnityMain` 仍接近单核打满（~929 ms/s），`syscall` 路径等仍有继续优化空间。
4. **多开管理 UI 面板**：底层端口、命名管道与共享内存已按 `LAE_INSTANCE_ID` 隔离，多开可视化管理 UI 待后续迭代。
5. **Debug 运行库依赖待清理**：整合包中 `bin\r8Brain.dll` 暂依赖 `ucrtbased.dll` / `vcruntime140d.dll`，后续版本将重编为纯 Release 构建以移除调试运行库。

---

## English Summary (`PROGRESS.md`)

- **Stage 0–3**: Completed across Alpine (`STAGE1_READY`), Ubuntu Stage 2 (`vkmark 5004`, `4096/4096` exact pixel readback), and A13 / A15 / A16 / A17 / crDroid 13.1 Android boots.
- **Stage 4**: Playable on **Android 17 (`57.51 FPS`, `95.4%` locked 60)** and **crDroid 13.1 Tablet (`55.53 FPS`, `92.3%` locked 60)** in *Arknights* stage 14-21 pure combat (4 physical cores pinned) with open-source **DigitalisX64** + `patches/0016` & `0018`, 200 MHz Hyper-V LAPIC, `while let` WASAPI audio (`0` XRUN), Phase 6 batching, SLIRP `MTU=16000` (`adb push 1136.9 MB/s`), and persistent `GFXSCA01` `ShaderCache`.
- **Stage 5 (Completed — M5.1–M5.5 / [`v0.5.5`](https://github.com/long45343/Oh-My-ArknightsEmu/releases/tag/v0.5.5))**:
  - `M5.1` (`cdd46ed`): `gfxstream` on-demand double-buffered SHM (`Local\lae-fb-<id>`) + `/MT` `external_renderer_ipc.dll` (1–2 ms MAA screencap, works minimized).
  - `M5.2` (`fe766d8`): `crosvm` Named Pipe control server (`\\.\pipe\lae-ctrl-<id>`), `WS_CHILD` embedding, MAA touch IPC + `MuMuManager.exe` (`6.3.2.0`), clean ACPI S5 shutdown.
  - `M5.3` (`e69b23b`): Keymap engine & XInput gamepad backend (`keymap_engine.rs`, `gamepad_xinput.rs`).
  - `M5.4` (`14e5a4e`): Native Win11 Flutter desktop shell (zero browser engine, Mica theme, smooth aspect-locked resize, fast `postedFrameSeq` boot, stale-offline ADB recovery, `os error 1450` retry).
  - `M5.5` (`5bf8e96`): Visual drag-and-drop Keymap Editor (30fps triple-buffered SHM texture), click-through HUD (`F1` toggle), Media Foundation hardware H.264 MP4 recorder, key forwarding + Alt-Tab release, portable mode + `package-release.ps1`, published as `v0.5.5` (`flutter analyze` clean, `flutter test` 4/4).
- **Open Items & Limits**: Clean-env re-runs of `fetch-berberis-deps.sh`, `scripts/image/*`, and `launch-a17.ps1` remain untested; crDroid 13.1 still lacks A17's `glUnmapBuffer` bypass patch; single-core JIT headroom remains tight in peak waves; multi-instance manager UI is deferred (instance-ID isolation is already reserved); `bin/r8Brain.dll` still references Debug CRT DLLs (`ucrtbased.dll` / `vcruntime140d.dll`) and should be rebuilt as pure Release.

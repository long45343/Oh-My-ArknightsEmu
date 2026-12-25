# 第三方组件与许可证说明（Third-Party Notices）

**Oh-My-ArknightsEmu** 的原创源码改动、脚本、补丁集及组合发行作品采用 **GNU GPLv3**（见根目录 [LICENSE](../LICENSE)）开源。仓库内随附与外部拉取的上游组件均使用与 GPLv3 兼容的宽松开源协议，各自版权与原始许可归原作者所有。

> **English Summary**: Original modifications, scripts, patches, and the combined work in Oh-My-ArknightsEmu are licensed under **GNU GPLv3** ([LICENSE](../LICENSE)). Bundled and externally fetched upstream components retain their original GPLv3-compatible permissive licenses listed below.

## 1. 仓库内直接跟踪的上游组件

| 组件 | 路径 | 上游许可证 | 说明 / 基于版本 |
|---|---|---|---|
| **crosvm** | [`src/crosvm/`](../src/crosvm) | BSD-3-Clause | 基于 commit `c41a3d34c2a0074262ae7f4630a5b45f7cb586ad`（2026-11-21），含 Windows WHPX、200 MHz LAPIC、显示、WASAPI 音频、`virtio-snd`、SLIRP 高速网络、命名管道控制端、`WS_CHILD` 嵌入、按键映射引擎与 XInput 手柄后端修改。 |
| **AOSP gfxstream / aemu / angle / flatbuffers / libdrm** | [`src/aosp/`](../src/aosp) | Apache-2.0 / BSD / MIT | 含 C++20 适配、Vulkan 设备扩展白名单（`0012`）、`GFXSTREAM_ASG_BUFFER_MB`、`GFXSCA01` 持久化着色器缓存与按需共享内存帧导出（`ShmFrameExporter`）；详细声明见 `src/aosp/hardware/google/gfxstream/LICENSE`。 |
| **Windows gfxstream 参考快照** | [`src/ref-gfxstream-win/`](../src/ref-gfxstream-win) | Apache-2.0 | 早期 Windows 端调试对照快照。 |
| **berberis-shim** | [`src/berberis-shim/`](../src/berberis-shim) | Apache-2.0 | 脱离 Soong 用 NDK 独立编译 `libberberis_arm64.so` 的极简桩库。 |

## 2. 外部按版本拉取的组件（`scripts/build/fetch-berberis-deps.sh`）

因 `src/digitalis/` 与 `src/aosp-extra/` 内含 12 个嵌套 `.git` 仓库及跨目录 Linux 软链，无法直接整棵提交进父仓库，由 [`scripts/build/fetch-berberis-deps.sh`](../scripts/build/fetch-berberis-deps.sh) 按下表固定 commit 拉取并应用 `patches/0016` 与 `patches/0018`：

| 目录 | 仓库地址 | 锁定 Commit | 原许可证 / 补丁 |
|---|---|---|---|
| `src/digitalis/binary_translation` | `https://github.com/DigitalisX64/platform_frameworks_libs_binary_translation.git` | `5d66dd11e23f7822c13ef7f8f50b64d01bdcaf5d` | Apache-2.0（含本地补丁 `patches/0016`、`patches/0018`） |
| `src/digitalis/digitalis_prebuilts` | `https://github.com/DigitalisX64/digitalis_prebuilts.git` | `631dc9b3fae1a55bff2aa9f67bc546a09c3365fc` | Apache-2.0 |
| `src/digitalis/digitalis` | `https://github.com/DigitalisX64/digitalis.git` | `8c47635c96bc01bcef55924b695bf1de4abfa7c6` | Apache-2.0 |
| `src/aosp-extra/art` | `https://android.googlesource.com/platform/art` | `6484611fd45e69db9f33f98bfd6864014b030ecf` | Apache-2.0 |
| `src/aosp-extra/bionic2` | `https://android.googlesource.com/platform/bionic` | `731631f300090436d7f5df80d50b6275c8c60a93` | BSD / Apache-2.0 |
| `src/aosp-extra/googletest` | `https://github.com/google/googletest` | `29c6d63146d587e062217a5dfbbbaaedfab04f9e` | BSD-3-Clause |
| `src/aosp-extra/libbase` | `https://android.googlesource.com/platform/system/libbase` | `6d19b5c690fa4220c10e42c2326150bbd4d4b7bb` | Apache-2.0 |
| `src/aosp-extra/libcxx` | `https://android.googlesource.com/platform/external/libcxx` | `4f4a65c06cecf421b56b9fea867d3aa7200f7f1a` | Apache-2.0 with LLVM Exception |
| `src/aosp-extra/libprocinfo` | `https://android.googlesource.com/platform/system/libprocinfo` | `e8bf00215cb2175a87c38deb9ae3ff5a441ffd18` | Apache-2.0 |
| `src/aosp-extra/libziparchive` | `https://android.googlesource.com/platform/system/libziparchive` | `2c0111226f2a666d416afb1ece6ff25906aea850` | Apache-2.0 |
| `src/aosp-extra/lnh` | `https://android.googlesource.com/platform/libnativehelper` | `aef2939781fc0b57b4477df7160935cdf5697919` | Apache-2.0 |
| `src/aosp-extra/native_bridge_support` | `https://android.googlesource.com/platform/frameworks/libs/native_bridge_support` | `b41bf84a958aad713dd7f1e3e0b9f39a03701b4d` | Apache-2.0 |

## 3. 桌面启动器与发行包相关组件

| 组件 | 位置 / 用途 | 许可证 | 说明 |
|---|---|---|---|
| **Flutter Engine / Dart SDK** | [`ui/`](../ui)（桌面启动器） | BSD-3-Clause | 原生 Win11 桌面 UI 框架，零浏览器内核、零第三方 Win32 插件依赖。 |
| **crDroid 13.1 / AOSP (Cuttlefish)** | Release 便携整合包 `images/`（可选） | Apache-2.0 / GPLv2 | 预构建平板镜像，配合开源转译方案 DigitalisX64，不含闭源商业转译库。 |

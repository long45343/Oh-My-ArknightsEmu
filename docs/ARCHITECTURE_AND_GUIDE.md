# 架构、构建、镜像处理与排障手册（Architecture & Guide）

> **语言说明**：本技术手册保留完整英文原章节以便对照上游源码与编译参数；项目总览、实话测试状态与中文快速上手请先阅读根目录 [README.md](../README.md) 与 [PROGRESS.md](../PROGRESS.md)。  
> **许可证更新**：本项目整体遵循 **GNU GPLv3**（见 [LICENSE](../LICENSE)），第三方源码组件分别遵循各自兼容 GPLv3 的原始许可（见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)）。

---

This document consolidates the engineering details for building, packaging, running, and debugging **LongAndroidEmu** (Windows 11 + `crosvm` + `WHPX` + `gfxstream` + `DigitalisX64`).

---

## 1. Host Build Toolchain & Dependencies

### 1.1 Environment Setup (`scripts/env.sh`)

On Windows (Git Bash / MSYS2), source [`scripts/env.sh`](../scripts/env.sh) before invoking `cargo` or `cmake`:

```bash
source scripts/env.sh
```

`scripts/env.sh` automatically configures:
- Portable tools if placed under `toolchain/` (`protoc`, `ninja`, `cmake-*`, `llvm/clang+llvm-*`, `cargo`, `rustup`), falling back to system `PATH`.
- Visual Studio MSVC BuildTools & Windows 10/11 SDK via `vswhere.exe` (`INCLUDE`, `LIB`, `WINSDK_RC_EXE`).
- `CARGO_TARGET_DIR=$PWD/build/crosvm-target` and `GFXSTREAM_PATH=$PWD/build/gfxstream/host`.

### 1.2 Building `gfxstream_backend.dll`

```bash
bash scripts/build/build-gfxstream.sh -j 12
```

Requires `clang-cl`, `lld-link`, `llvm-lib`, and Windows SDK `rc.exe`. Key compile flags: `/std:c++20`, `MultiThreadedDLL`, and `-DGFXSTREAM_UNSTABLE_VULKAN_EXTERNAL_SYNC=1`. Output is written to `build/gfxstream/gfxstream_backend.dll` and copied next to `crosvm.exe`.

### 1.3 Building `crosvm.exe`

```bash
bash scripts/build/build-crosvm.sh
```

Required Cargo features (omitting `whpx` causes immediate exit `0xE0000095`; omitting `vulkan_display` deadlocks `create_surface` forever):

```text
android-sparse,audio,balloon,gpu,haxm,stats,pvclock,whpx,gfxstream,gfxstream_display,vulkan_display
```

**Required runtime DLLs beside `crosvm.exe`** (`build/crosvm-target/release/`):
- `gfxstream_backend.dll` (built above)
- `libEGL.dll`, `libGLESv2.dll` (emulator ANGLE build ~12.5 MB, with Vulkan backend support — D3D11-only ANGLE rejects Skia `#version 310 es` shaders), `d3dcompiler_47.dll`, `vulkan-1.dll`, `libslirp-0.dll`

> Never rebuild `crosvm.exe` while a VM is running (`libslirp-0.dll` file lock triggers `os error 32`).

### 1.4 Fetching & Building DigitalisX64 (`libberberis_arm64.so`)

Why `src/digitalis/` and `src/aosp-extra/` are **not** committed directly into the Git tree:
1. Together they contain **12 nested `.git` directories** (`binary_translation`, `digitalis_prebuilts`, `digitalis`, plus 9 AOSP repos). Adding them to the parent Git repo would record broken gitlinks (`160000`) without submodules or bloated upstream blobs.
2. Several AOSP repositories (`bionic2`, `libbase`, `libcxx`, `libprocinfo`) contain Linux relative symlinks that become broken stubs on standard Windows checkouts unless staged cleanly.
3. Combined size exceeds 145 MiB across 1,500+ third-party files.

Instead, clone exact pinned commits, apply LongAndroidEmu's local patches (`0016`, `0018`), and copy required `bionic/include/{platform,private}` headers with:

```bash
bash scripts/build/fetch-berberis-deps.sh
```

Building `libberberis_arm64.so` in WSL (recommended ext4 staging) or hybrid Windows/WSL:
- Check WSL tools first: `wsl -u root -- bash scripts/wsl-check-tools.sh`
- WSL local ext4 build (`BERBERIS_BUILD=/tmp/bb`): `wsl -u root -- bash scripts/build/berberis_build_wsl.sh all`
- Full Digitalis build helper: `wsl -u root -- bash scripts/build/digitalis-build.sh --init` / `--fast` / `--test`

### 1.5 Building MAA IPC & MuMu12 Shim (`scripts/build/build-maa-ipc.sh`)

```bash
bash scripts/build/build-maa-ipc.sh
```

Builds the MuMu12-compatible IPC bridge and shim directly into `build/crosvm-target/release/shell/`:
- `shell/sdk/external_renderer_ipc.dll` (statically linked `/MT`, depends only on `KERNEL32.dll`, reads `Local\lae-fb-<id>` double-buffered SHM for 1–2 ms screencaps).
- `shell/MuMuManager.exe` (reports `6.3.2.0` compatibility metadata and routes MAA touch commands into `\\.\pipe\lae-ctrl-<id>`).

### 1.6 Building Flutter Desktop Shell (`scripts/build/build-ui.sh`) & Packaging (`scripts/build/package-release.ps1`)

```bash
bash scripts/build/build-ui.sh
```

`build-ui.sh` invokes `cmake -G Ninja` with MSVC `cl.exe`, `rc.exe`, and `mt.exe` directly — bypassing MSBuild `MSB8036` errors (missing UWP `UAP.props`) on minimal Desktop-only Windows SDK installations. `flutter.bat` is resolved automatically from `FLUTTER_BAT`, `FLUTTER_ROOT`, or `PATH`. `Runner.rc` embeds `runner.exe.manifest` directly as `RT_MANIFEST` (`1 24`) alongside `/MANIFEST:NO` to avoid `LNK1327` / `RC2135`.

To assemble a standalone portable release directory (and optional `.7z`/`.zip` archive):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build/package-release.ps1 -Version 0.5.5 -IncludeImages -CreateArchive
```

Both `lae_bridge.cpp` and `scripts/launch/{common,launch-crdroid13}.ps1` auto-detect layout:
- **Dev repository**: `build\crosvm-target\release\crosvm.exe` + `guest\crdroid13\crdroid13-disk.img`.
- **Portable release**: `bin\crosvm.exe` (plus bundled `bin\adb.exe`, `bin\adbkey`, and `bin\shell\*`) + `images\disk.qcow2` (`vendor.img`, `initrd.cpio`, `kernel`).

---

## 2. Core Engine Architecture & Key Fixes

### 2.1 Graphics Pipeline (`gfxstream` + `ANGLE` + Phase 6)

- **Mandatory gfxstream**: Windows `GpuDisplay::framebuffer_region()` returns `None` (`Scanout::flush()` returns `ErrUnspec`). Software/2D scanout cannot put pixels on screen; `gfxstream` is architecturally required.
- **`ANGLE_DEFAULT_PLATFORM=vulkan` + no `wsi=vk`**: Skia emits `#version 310 es` shaders rejected by ANGLE D3D11 (`300 es`), causing white screens. Passing `wsi=vk` causes black windows on `egl=emulation` guests (`useVulkanNativeSwapchain: false` GL post path works cleanly).
- **Phase 6 Guest Transfer & Buffer Coalescing (`scripts/image/`)**:
  - `AddressSpaceStream::writeFully` coalesces writes `<= 992 KiB` (`0xf8000`) into `IOStream::alloc` (`m_buf`) instead of triggering per-call virtio-gpu fences (`libOpenglSystemCommon.so`).
  - `glGenBuffers` pool allocates 64 buffer IDs per host round-trip for small requests.
  - `HostConnection::connect` ASG route fix avoids falling back from `virtio-gpu-asg` to `VirtioGpuPipeStream` when `ro.hardware.egl=emulation`.
  - `glUnmapBufferAEMU` (`GL_MAP_FLUSH_EXPLICIT_BIT`) skips redundant `476–829 MB/s` Type-3 unmap uploads.
- **Host Persistent ShaderCache (`GFXSCA01`)**: `ShaderCache.cpp` persists compiled shaders (up to `16384` entries / `128 MiB`, `kFlushThreshold=64`) to `GFXSTREAM_SHADER_CACHE_PATH`.
- **Configurable ASG Buffer (`GFXSTREAM_ASG_BUFFER_MB`)**: Defaults to `4 MiB` (`1`/`2`/`4`/`8` MiB supported) in `virtio-gpu-gfxstream-renderer.cpp` + `VirtioGpuFrontend.cpp`.

### 2.2 Hyper-V Timing, Physical Core Topology & Pacing

- **200 MHz LAPIC Timer**: Measured WHPX LAPIC frequency (`200.0182 MHz`, fixed from `100 MHz`) + `HYPERV_CPUID_INTERFACE` (`Hv#1`) + `HV_MSR_HYPERCALL_AVAILABLE | HV_MSR_VP_INDEX_AVAILABLE`, eliminating Linux 6.12 PIT calibration jitter and 4 ms sawtooth intervals.
- **True Physical Cores (`--no-smt`)**: `cpuid.rs` + `whpx` handle AMD `0x8000_001E` extended topology; launchers default to 4 physical cores (`--cpu-affinity 0=0:1=2:2=4:3=6`, `mitigations=off`).
- **SurfaceFlinger VSync Pacing (T4)**: Guest `/vendor/build.prop` sets `ro.surface_flinger.running_without_sync_framework=false` and clears `debug.sf.latch_unsignaled` / `debug.sf.disable_backpressure`.

### 2.3 Windows Audio (`win_audio` + `virtio-snd`)

- Fixed WASAPI 10 ms engine tick (`480 frames`) vs Guest `1024 frames` period mismatch: `async_stream.rs` (`DeviceRendererWrapper::commit`) drains all queued periods with `while let` instead of `if let`, and `stream_info.rs` invalidates cached endpoints on `SET_PARAMS`.
- `device_virtio_snd/src/common_backend/` emits `VIRTIO_SND_EVT_PCM_PERIOD_ELAPSED` events back to the guest (`patches/0017`).

### 2.4 SLIRP Networking (`MTU=16000` + `WaitForMultipleObjects`)

- `SLIRP_MTU=16000`, `VIRTIO_NET_F_MTU` advertised, `SLIRP_BUFFER_SIZE=4 MiB`.
- Eliminated `WSAPoll(..., 1)` 1 ms stalls and per-packet heap concatenation via preallocated `tx_buf` and `WaitForMultipleObjects` fast path (`adb push` measured `1136.9 MB/s`, `adb pull` `137.8 MB/s`).
- Guest Cuttlefish note: set `ro.vendor.disable_rename_eth0=1` (prevents `buried_eth0` breaking `ConnectivityService`) and `ip rule add pref 1000 from all lookup main` (fixes Android policy routing `unreachable` rule blocking ADB TCP replies).

### 2.5 Lifecycle & Input

- **Graceful Shutdown**: Closing the crosvm window triggers `CROSVM_WINDOW_CLOSE_CMD` asynchronously (`adb ... setprop sys.powerctl shutdown`), giving clean ACPI S5 power-off (~2s) before fallback kill timeout (`CROSVM_WINDOW_CLOSE_TIMEOUT_SECS`, default 60s).
- **Input**: Pass `--input "mouse[path=/dev/input/event0]"` and `--input "multi-touch[path=/dev/input/event1,name=crosvm-touch]"` without explicit touch `width/height` so coordinates align automatically with `--gpu displays=`.

### 2.6 Product Shell, MAA IPC, Keymap & Recording Architecture (Stage 5)

- **On-Demand SHM Frame Export (`ShmFrameExporter` / `Local\lae-fb-<id>`)**: `gfxstream` exports frames into double-buffered Named Shared Memory on demand using a seqlock header, enabling 1–2 ms screencaps for MAA, PNG screenshots (`pictures\`), and recording even when the window is occluded or minimized. Readers on `FILE_MAP_READ` views must use naturally-atomic x64 volatile 64-bit loads + `MemoryBarrier()`, never `InterlockedCompareExchange64`.
- **Control Named Pipe (`\\.\pipe\lae-ctrl-<id>`)**: `crosvm`'s `control_pipe.rs` serves JSON commands for window rect/visibility updates, MAA touch injection, runtime keymap hot-reload (`load_keymap` / `set_keymap` / `set_keymap_enabled`), status polling, and graceful shutdown.
- **Native `WS_CHILD` Embedding & Smooth Resizing**: Passing `LAE_PARENT_HWND` and `LAE_CHILD_RECT` embeds the `crosvm` rendering HWND directly inside the Flutter Win32 host window (`FLUTTERVIEW` sits underneath in Z-order with zero extra VRAM copies during gameplay). Aspect ratio is enforced via `WM_SIZING`, `WM_ENTERSIZEMOVE`/`WM_EXITSIZEMOVE` are forwarded to the child HWND (preventing swapchain rebuild storms during drag), and resize updates call `SetWindowPos(..., SWP_ASYNCWINDOWPOS)` directly. Keyboard events (`WM_KEYDOWN`/`WM_KEYUP`) are forwarded to `crosvm_hwnd_` with `WM_ACTIVATE(WA_INACTIVE)` release on Alt-Tab.
- **Visual Keymap Editor, HUD & Hardware Recording**:
  - `lae_shm_texture.{h,cpp}` exposes a triple-buffered 30fps `FlutterDesktopPixelBuffer` texture behind the drag-and-drop Keymap Editor (`ui/lib/widgets/keymap_editor.dart`).
  - `lae_hud_overlay.{h,cpp}` renders premultiplied-ARGB keycaps on a click-through `WS_EX_LAYERED | WS_EX_TRANSPARENT` popup toggled via `F1` or Settings.
  - `lae_recorder.{h,cpp}` converts SHM RGBA frames to BT.709 NV12 and encodes H.264 MP4 via Windows Media Foundation `IMFSinkWriter` (`MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS`, with software MFT fallback and clean `Finalize()`).

---

## 3. Guest Disk & Image Tooling (`scripts/image/`)

Guest partitions live under a local (untracked) `guest/<profile>/` directory using the 12-partition Cuttlefish GPT scheme (`super`, `userdata`, `metadata` 64 MiB, `misc`, `vbmeta_*`, `boot_a`, `init_boot_a`, `vendor_boot_a`, `frp` >= 512 KiB).

- `lpinfo.py` / `lpdump.py` / `lpunpack.py` / `lppatch_multi.py`: Inspect or relocate/replace logical partitions (`system_a`, `vendor_a`) inside `super.img` (`liblp`). Remember raw partitions inside GPT start after `+1 MiB` `super` partition offset.
- `fstab_transform.py` + `cpio_patch.py`: Strip `avb` flags and move `/vendor` to `/dev/block/vdb` (`erofs`) inside `initrd` ramdisk via equal-length `#`-padded overwrite (preserves cpio layout).
- `copy_labels.py` / `label_tree.py` / `label_vendor.py`: **Mandatory** when repacking EROFS `vendor` in WSL (`fsck.erofs --extract` strips `security.selinux` xattrs, and `mkfs.erofs --file-contexts` may silently fail in some builds — restore exact source xattrs via `copy_labels.py` before `mkfs.erofs`).
- `deploy-crdroid13.sh`, `patch-crdroid13-vendor.sh`, `patch-a17-vendor-*.sh`: Automated WSL deployment and binary vendor patchers (accept `$1` target image path and `ADB_PUBKEY` env var).

---

## 4. Patch Index (`patches/`)

| ID | Target | Status | Summary |
|---|---|---|---|
| `0001` | crosvm | Reverted | Stage 1 2D flush probe (Windows backend has no 2D framebuffer). |
| `0002`–`0004` | gfxstream | Active | C++20 fixes, drop `-Werror`, Windows Vulkan path stubs. |
| `0005` | crosvm | Active | Window sizing propagation. |
| `0006` | Mesa | Reference | Historical guest Mesa gfxstream patch. |
| `0007` | crosvm | **Do NOT Apply** | `MWMO_INPUTAVAILABLE` causes tight message-loop spin & gigabyte logs. |
| `0008`–`0009`, `0011` | gfxstream | Reverted | Unknown Vulkan struct skip / generic zero-fill experiments (breaks wire stream). |
| `0010` | crosvm | Superseded | Early debug probes; replaced by `0013`. |
| `0012` | gfxstream | Active | Vulkan device extension whitelist for Vulkan 1.4 compatibility. |
| `0013` | crosvm | Active | Clean Windows host fixes and `vulkan_display` wiring. |
| `0014` | crosvm | Active | SLIRP `--net-hostfwd` support and vhost-user queue init fix. |
| `0015` | crosvm | Reverted | WASAPI buffer-size experiment (superseded by `0017` + `while let` drain). |
| `0016` | Digitalis (`binary_translation`) | Active (`fetch-berberis-deps.sh`) | Include generated `intrinsics-inl.h` inside `berberis::intrinsics`. |
| `0017` | crosvm | Active | `virtio-snd` `PERIOD_ELAPSED` event queue + `win_audio` ring fixes. |
| `0018` | Digitalis (`binary_translation`) | Active (`fetch-berberis-deps.sh`) | `OptimizeTbi` pass, Two-Gear async queue, IBC epoch fixes, leaf-call inlining, `read_flags_optimizer` UB fix. |

---

## 5. Pitfall Reference (`K1`–`K45`)

| # | Symptom | Root Cause | Resolution |
|---|---|---|---|
| K1 | Window opens but stays white forever | Built without `vulkan_display` feature (`host_display_receiver.recv()` deadlocks) | Rebuild with `vulkan_display` |
| K2 | Guest `screencap` works, host window black | `--gpu ...,wsi=vk` used with GLES guest | Remove `wsi=vk` |
| K3 | White screen + 434 Skia shader errors | ANGLE using D3D11 (`300 es` only vs Skia `310 es`) | Set `ANGLE_DEFAULT_PLATFORM=vulkan` + copy 12.5 MB ANGLE `libGLESv2.dll` + `vulkan-1.dll` |
| K4 | Instant exit with `Internal Vulkan error (-3)` | Missing `vulkan-1.dll` | Copy all required ANGLE/Vulkan runtime DLLs beside `crosvm.exe` |
| K5 | Instant exit `0xE0000095` | Built without `whpx` feature | Rebuild with `whpx` feature |
| K6 | Immediate reboot on boot | `avb=` / verity options left in ramdisk fstab | Strip `avb*` via `fstab_transform.py` |
| K7 | `apexd-bootstrap` `SIGABRT` loop | Multiple HAL APEX variants in `/vendor/apex` | Select explicitly via `androidboot.vendor.apex.*` kparams |
| K8 | Hangs on `PersistentDataBlockService init timeout` | Missing `frp` GPT partition | Add >= 512 KiB `frp` partition |
| K9 | `system_server` killed by 65s watchdog | Host-dependent lights/oemlock HAL blocking | Move unused HAL APEXs out of `/vendor/apex` |
| K10 | `SystemSensorManager.nativeCreate` hangs | Sensors multihal waits on missing host socket | Clear `/vendor/etc/sensors/hals.conf` |
| K11–K12 | `updatable crashing` loop despite `.rc.bak` | `init` loads any file containing `.rc` in filename; failing `bt_hci`/`rild`/`seriallogging` | Remove unused `.rc` files from directory cleanly |
| K13–K16 | EROFS vendor services fail even in `permissive`, or missing files | `fsck.erofs` drops `security.selinux` xattrs (and can silently skip files); `--mount-point=/system` doubles path | Restore xattrs with `copy_labels.py` / `label_vendor.py`; verify critical binaries with `dump.erofs` |
| K17–K19 | ADB `offline` or apps report no internet | `rename_eth0` renames to `buried_eth0`; Android policy routing `unreachable` rule; `adbd` not restarted | Set `ro.vendor.disable_rename_eth0=1`, add `ip rule add pref 1000 from all lookup main`, restart `adbd` on port 5555 |
| K20–K23 | No mouse/touch, offset clicks, 400 ms drag stutter | Missing `--input`, mismatched touch `width/height`, backoff on `os error 232` empty read | Pass `--input` without touch geometry; sleep `1 ms` on pipe empty read; physical mouse uses raw input |
| K24–K25 | Guest `/metadata` stops logging or host log explodes | `metadata` is 64 MiB; pipe error loop spam | Use `logcat -r 4096 -n 3` rotation |
| K26–K30 | `os error 1450`, `os error 32`, `os error 5`, `run` assert, `--name` panic | Host commit pressure, locked `libslirp-0.dll`, readonly disk, missing `run-mp`, unimplemented `set_thread_name` | Wait for cache/lower `--mem`; stop VM before build; use writable disks; always use `run-mp` without `--name` |
| K31–K34 | `/init error -2`, missing `.ko.gz`, 13s exit, host `e2fsck` fails | CRLF scripts, unpacked `.ko`, `Start-Process -WindowStyle Hidden`, dm-default-key `/data` | Strictly enforce LF; keep `.ko.gz`; launch in normal shell/background; inspect `/data` via `adb` only |
| K35 | Audio chops into 40ms/50ms slices (12 XRUN/s) | `win_audio` `commit()` drained only 1 period per 10ms tick | Fixed via `while let` loop in `async_stream.rs` + `0017` `PERIOD_ELAPSED` |
| K36 | Massive `476–829 MB/s` `glUnmapBufferAsyncAEMU` uploads | Missing `!(access & GL_MAP_FLUSH_EXPLICIT_BIT)` check | Patched in guest `libGLESv2_enc.so` (`patch-a17-vendor-unmap.sh`) & host decoder |
| K37 | 4 ms frame-time sawtooth / PIT fallback on AMD | WHPX LAPIC empirically `200 MHz`, Linux 6.12 requires Hyper-V MSRs | Fixed `200_000_000` Hz + `Hv#1` / `HV_MSR_HYPERCALL_AVAILABLE` |
| K38 | `--no-smt` still shows HT siblings on AMD | AMD `0x8000_001E` topology leaf unmasked | Masked in `cpuid.rs` / `whpx` + `--cpu-affinity 0=0:1=2:2=4:3=6` |
| K39 | Game crashes ~6s after attaching `strace` | Anti-debug `ptrace` check | Never attach `strace`/`ptrace`; use `simpleperf` + `ftrace` |
| K40 | `GFXSTREAM_ASG_SPIN_US > 0` wastes CPU | RenderThread spin burns ~0.36 host core without FPS gain | Keep default `0` |
| K41 | `flutter build windows` fails with `MSB8036` (`UAP.props`), missing `winuser.rh`, or `LNK1327` | Minimal Desktop-only WinSDK lacks UWP props and `winuser.rh`; CMake manifest embed fails on temp files | Use `scripts/build/build-ui.sh` (Ninja + MSVC), `#if __has_include(<winuser.rh>)`, `1 24` manifest in `Runner.rc`, and `/MANIFEST:NO` |
| K42 | `lae_ui.exe` crashes with `0xC0000005` reading SHM seqlock | `InterlockedCompareExchange64` issues a write cycle (`lock cmpxchgq`) on `FILE_MAP_READ` (`PAGE_READONLY`) memory | Use naturally-atomic x64 volatile 64-bit load + `MemoryBarrier()` |
| K43 | Flutter tooltips/menus clipped behind embedded VM screen | `crosvm` `WS_CHILD` sits above `FLUTTERVIEW` in Win32 Z-order | Render rail tooltips as native `WS_POPUP | WS_EX_TOPMOST` and power menu via `TrackPopupMenuEx` |
| K44 | Choppy window drag-resizing inside embedded host | `crosvm` never sees `WM_ENTERSIZEMOVE`/`WM_EXITSIZEMOVE` and rebuilds ANGLE/Vulkan swapchain every pixel | Forward size-move messages to `crosvm_hwnd_`, apply `WM_SIZING` aspect lock, and reposition with `SWP_ASYNCWINDOWPOS` |
| K45 | 3-button nav stops responding and shutdown hangs ~30s after VM restart | Persistent `adb` server holds stale TCP `127.0.0.1:6520 offline` entry | Auto-run `adb disconnect` + `adb connect` on connection/offline errors in `AdbService` and `common.ps1` `CROSVM_WINDOW_CLOSE_CMD` |

---

## 6. Debugging Checklist

- **Host hangs/deadlocks**: Attach ProcDump (`procdump64 -accepteula -mm <run-main-pid> dump.dmp`) on the `run-main` child process (not the broker), then analyze symbols in `cdb` (`~*kv; q`).
- **Display liveness**: Three identical screenshots at the launcher do not imply a freeze; launch Settings (`am start -n com.android.settings/.Settings`) and compare frame hashes or check `dumpsys SurfaceFlinger | head -20`.
- **Network / ADB quick check** inside guest:
  ```bash
  getprop sys.boot_completed
  ip -4 addr; ip rule; ip route
  nc -w 2 10.0.2.4 5555
  ```

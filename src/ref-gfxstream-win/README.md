# GPU-Accelerated Linux Desktop in crosvm on Windows

## Project Goal

Run a fully GPU-accelerated Linux desktop (CachyOS with KDE Plasma) inside crosvm on a Windows host, using gfxstream for Vulkan passthrough to an Intel Arc B390 GPU.

## Status: Partially Working

**Working:**
- CachyOS boots in crosvm with WHPX (Windows Hypervisor Platform)
- Vulkan rendering works: `vkcube` and `vkmark` (1324 FPS) both run correctly
- Vulkan WSI (Window System Integration) renders to the crosvm host window via SHM path
- Guest Mesa gfxstream Vulkan ICD built from source with 4 patches applied
- SSH access to the VM over port-forwarded networking (slirp)

**Not working:**
- OpenGL via Zink (Mesa's OpenGL-over-Vulkan) hangs during initialization
- Root cause identified but fix not yet validated (see "Zink Issue" section below)
- Mouse input doesn't work in the VM window
- Guest filesystem occasionally fails to mount after unclean shutdowns

## Architecture

```
Guest (CachyOS Linux)          Host (Windows 11)
+-------------------+          +-------------------+
| GL app            |          |                   |
|   v (Zink)        |          |                   |
| Vulkan app        |          |                   |
|   v               |          |                   |
| libvulkan_gfxstream.so       |                   |
| (Mesa gfxstream ICD)         |                   |
|   v (virtio-gpu DRM)         |                   |
+------|------------+          |                   |
       | virtio-gpu            |                   |
+------|------------------------|---------+        |
| crosvm (WHPX)               |          |        |
|      v                       v          |        |
|  virtio-gpu device    gfxstream_backend.dll      |
|                         v                |        |
|                    VkDecoder             |        |
|                         v                |        |
|                    Intel Vulkan driver   |        |
|                    (igvk64.dll)          |        |
+------------------------------------------+        |
                                           |        |
                                    Intel Arc B390  |
                                           +--------+
```

## Build Environment

### Prerequisites
- Windows 11 with Hyper-V / WHPX enabled
- Visual Studio Build Tools (MSVC / ClangCL)
- Rust toolchain (stable, MSVC target)
- CMake
- MSYS2 (for some build dependencies)
- Python 3

### Directory Layout
```
C:\Users\<user>\Development\crosvm-project\
  aosp-root/                    # AOSP gfxstream source
    hardware/google/gfxstream/  # gfxstream host library
  crosvm/                       # crosvm source
  gfxstream-build/              # CMake build directory for gfxstream
  vm/                           # VM images
    disk.img                    # 30GB CachyOS disk image
    vmlinuz-installed           # Linux kernel
    initramfs-installed.img     # Initramfs
  logs/                         # Runtime logs (can grow very large!)
  crashes/                      # WER crash dumps
```

### Building gfxstream (C++ host library)

```bash
cd crosvm-project/gfxstream-build
cmake --build . --config Release
# Copy DLL to crosvm release directory:
cp gfxstream_backend.dll ../crosvm/target/release/
```

The CMake project was originally configured with:
```bash
cmake . ../ -A x64 -T ClangCL
```
from inside the `gfxstream-build` directory, pointing at `aosp-root/hardware/google/gfxstream/`.

### Building crosvm (Rust)

```bash
cd crosvm-project/crosvm
cargo build --release --features all-msvc64,gfxstream,gfxstream_display,whpx
```

**Critical feature flags:**
- `all-msvc64` — Windows MSVC platform support
- `gfxstream` — GPU streaming backend (links gfxstream_backend.dll)
- `gfxstream_display` — Display window for GPU output
- `whpx` — Windows Hypervisor Platform (**required** or you get "no enabled hypervisor")

### Launching the VM

```
crosvm.exe --log-level info run-mp \
  --logs-directory "logs" \
  --mem 8192 --cpus 4 \
  --gpu "backend=gfxstream,vulkan=true,wsi=vk" \
  --display-window-keyboard --display-window-mouse \
  --rwdisk "vm/disk.img" \
  --initrd "vm/initramfs-installed.img" \
  --params "root=/dev/vda3 rw rootwait console=ttyS0,115200 module_blacklist=pcspkr" \
  --serial "hardware=serial,type=stdout,num=1,console=true" \
  --host-guid "crosvm-cachyos-01" \
  "vm/vmlinuz-installed"
```

SSH access: `ssh -p 2223 charlesmiller@172.23.0.10`

## Host-Side Patches (gfxstream)

All patches are in `patches/host/gfxstream-host-all.patch`. Summary:

### 1. Marshaling: Don't abort on unknown struct types
**Files:** `goldfish_vk_marshaling.cpp`, `goldfish_vk_reserved_marshaling.cpp`

The auto-generated marshaling code calls `abort()` when it encounters a Vulkan struct type it doesn't know. The guest Mesa (v26.1.0-devel) knows about more struct types than the host gfxstream (AOSP). Changed `abort()` to `fprintf(stderr, ...) + return` to skip unknown types gracefully.

### 2. VkDecoderGlobalState: Non-fatal ColorBuffer allocation failure
**File:** `VkDecoderGlobalState.cpp`

Changed `GFXSTREAM_ABORT` to error return (`VK_ERROR_OUT_OF_DEVICE_MEMORY`) when ColorBuffer allocation info lookup fails. This prevents the host process from crashing on certain resource import patterns.

### 3. DisplayVk: Non-fatal swapchain failure
**File:** `DisplayVk.cpp`

Made swapchain creation failure non-fatal. On Windows with Intel Arc, swapchain creation can fail due to surface extent mismatches. The fix clamps extents and continues.

### 4. SwapChainStateVk: Use surface currentExtent with clamping
**File:** `SwapChainStateVk.cpp`

Fixed swapchain extent calculation to use `currentExtent` from the surface capabilities and clamp to valid range.

### 5. CMakeLists: Build fixes for Windows
**Files:** `host/CMakeLists.txt`, `host/vulkan/CMakeLists.txt`

Minor build system fixes for Windows compilation.

## Host-Side Patches (crosvm)

Patches in `patches/host/crosvm-all.patch`. These are display/window management fixes for the GPU display on Windows.

## Guest-Side Patches (Mesa gfxstream ICD)

These are Python scripts that patch the Mesa gfxstream guest Vulkan ICD source code on the VM. They must be applied to the Mesa source tree at `~/mesa-git/src/mesa/` on the guest, then the driver rebuilt.

### 1. `patch_resourcetracker.py` — Filter external image format info
**Target:** `src/gfxstream/guest/vulkan_enc/ResourceTracker.cpp` (~line 7049)

Filters `VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO` from host queries during DRM format modifier emulation. The host (Windows) doesn't support `DMA_BUF` handle type, and sending this causes `VK_ERROR_FORMAT_NOT_SUPPORTED`.

### 2. `patch_usage_fix.py` — Ensure usage != 0 after stripping
**Target:** `ResourceTracker.cpp` (~line 7051)

After stripping `COLOR_ATTACHMENT_BIT` for LINEAR tiling compatibility, ensures `usage` is not zero (adds `TRANSFER_SRC|TRANSFER_DST` fallback).

### 3. `patch_aspect_fix.py` — Use COLOR_BIT for subresource layout
**Target:** `ResourceTracker.cpp` (~line 3960)

Uses `VK_IMAGE_ASPECT_COLOR_BIT` instead of `VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT` when querying subresource layout for DRM-modifier-emulated images. The host sees these as LINEAR tiling and doesn't understand plane aspects.

### 4. `patch_force_sw_wsi.py` — Force SHM WSI path
**Target:** `src/gfxstream/guest/vulkan/gfxstream_vk_wsi.cpp`

Forces the SHM (shared memory) presentation path instead of DMA-BUF export. The Intel Arc Windows driver crashes (null deref in `igvk64.dll`) when re-importing `OPAQUE_WIN32` external memory handles via `VkImportMemoryWin32HandleInfoKHR`. The SHM path copies pixels via CPU instead, which is slower but works.

### Building the guest Mesa driver

On the CachyOS guest:
```bash
cd ~/mesa-git/src
# Apply patches
python3 ~/patch_resourcetracker.py
python3 ~/patch_usage_fix.py
python3 ~/patch_aspect_fix.py
python3 ~/patch_force_sw_wsi.py

# Build
meson setup _build -Dbuildtype=debug -Doptimization=0 -Dwerror=false \
  -Dvulkan-drivers=gfxstream -Dgallium-drivers=zink,llvmpipe
ninja -C _build

# Set the ICD JSON api_version to 1.1.348 (the debug build may change it)
# Edit: ~/mesa-git/src/_build/src/gfxstream/guest/vulkan/gfxstream_vk_devenv_icd.x86_64.json

# Use the driver:
export VK_ICD_FILENAMES=~/mesa-git/src/_build/src/gfxstream/guest/vulkan/gfxstream_vk_devenv_icd.x86_64.json
```

**Important:** The built `libvulkan_gfxstream.so` gets **truncated to 0 bytes** every time the VM crashes. You must `rm` it and rebuild after each crash.

## The Zink Issue (OpenGL over Vulkan)

### Symptom
Any EGL/GL application using Zink (`MESA_LOADER_DRIVER_OVERRIDE=zink`) hangs during initialization. The process spins in `AddressSpaceStream::speculativeRead` calling `sched_yield()` in a tight loop, waiting for a host response that never comes.

### Root Cause (Identified)
The hang is in `vkGetPhysicalDeviceFeatures2` when called with instance extension `VK_KHR_get_physical_device_properties2` enabled. Zink creates its Vulkan instance with this extension.

The host-side `VkDecoderGlobalState::on_vkGetPhysicalDeviceFeatures2` (line ~1231) has conditional logic:

```cpp
if (instanceInfo->apiVersion >= VK_MAKE_VERSION(1, 1, 0) &&
    physdevInfo->props.apiVersion >= VK_MAKE_VERSION(1, 1, 0)) {
    vk->vkGetPhysicalDeviceFeatures2(physicalDevice, pFeatures);       // Path 1: works
} else if (hasInstanceExtension(instance, "VK_KHR_get_physical_device_properties2")) {
    vk->vkGetPhysicalDeviceFeatures2KHR(physicalDevice, pFeatures);    // Path 2: HANGS
} else {
    *pFeatures = {sType, 0};  // Path 3: destroys pNext → stream desync
    vk->vkGetPhysicalDeviceFeatures(physicalDevice, &pFeatures->features);
}
```

- **Path 1** (instance API >= 1.1): Works correctly. The core `vkGetPhysicalDeviceFeatures2` fills the entire pNext chain.
- **Path 2** (extension enabled, API < 1.1): The `vk->vkGetPhysicalDeviceFeatures2KHR` function pointer may be NULL or otherwise broken because the HOST's internal Vulkan instance may not have loaded the KHR extension dispatch. Calling it hangs or crashes.
- **Path 3** (no extension): Destroys the pNext chain by zeroing `*pFeatures`. The host then marshals a response with no pNext data, but the guest's unmarshal code expects data for every struct in the chain → stream desync → guest spins forever.

Zink creates instances with `VK_KHR_get_physical_device_properties2` but default API version (1.0), hitting Path 2.

### Proposed Fix (Not Yet Validated)
Change the condition to check function pointer availability:
```cpp
if (vk->vkGetPhysicalDeviceFeatures2) {
    vk->vkGetPhysicalDeviceFeatures2(physicalDevice, pFeatures);
} else if (vk->vkGetPhysicalDeviceFeatures2KHR) {
    vk->vkGetPhysicalDeviceFeatures2KHR(physicalDevice, pFeatures);
} else {
    // fallback...
}
```

This was implemented but could not be validated because repeated VM crashes corrupted the guest filesystem. A rebuild of crosvm also inadvertently dropped critical feature flags (`--features all-msvc64,gfxstream,gfxstream_display,whpx`), causing unrelated failures that consumed debugging time.

### How We Identified This

1. GDB backtrace of the hung process showed it stuck in `unmarshal_VkPhysicalDeviceVulkan12Features` inside `vkGetPhysicalDeviceFeatures2`
2. An LD_PRELOAD interceptor captured the exact pNext chain Zink builds (17 structs)
3. A test program calling `vkGetPhysicalDeviceFeatures2` with the same 17 structs **works** without instance extensions
4. The same test **hangs** when `VK_KHR_get_physical_device_properties2` is enabled on the instance
5. Bisection confirmed this single extension is the trigger

### Test programs
See `scripts/test_zink_exact.c`, `test_combo.c`, `test_narrow.c` etc. for the reproduction tests.

## Other Known Issues

### Intel Arc driver crash on external memory import
The Intel Arc B390 Windows driver (`igvk64.dll`) crashes with a null dereference when re-importing `OPAQUE_WIN32` external memory handles. This was confirmed via WinDbg crash dump analysis. Workaround: use SHM WSI path (see `patch_force_sw_wsi.py`).

### Guest libvulkan_gfxstream.so truncation
After any VM crash, the built `libvulkan_gfxstream.so` on the guest gets truncated to 0 bytes. Must delete and rebuild every time.

### ICD JSON api_version
The Mesa debug build sets `api_version` in the ICD JSON to `1.3.x` which can cause `VK_ERROR_INCOMPATIBLE_DRIVER`. Manually edit to `1.1.348`.

### Log file growth
`main_syslog.log` can grow to hundreds of GB. Monitor and clean regularly.

### WER crash dumps
Full crash dumps are ~100GB. Configure minidumps:
```
HKLM\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\crosvm.exe
  DumpType = 1 (minidump)
  DumpFolder = C:\path\to\crashes
```

## What Would Need to Happen Next

1. **Fix the Zink hang** — Apply and validate the `vk->vkGetPhysicalDeviceFeatures2` function pointer fix. The guest filesystem may need to be repaired first (`fsck` from a live USB or by mounting the disk image).

2. **Install patched Mesa driver as system default** — Currently requires `VK_ICD_FILENAMES` env var. Should install to `/usr/lib/` and update the ICD JSON.

3. **Fix mouse input** — Mouse doesn't work in the crosvm display window.

4. **Disable screen blanking** — The VM display blanks after inactivity, requiring keyboard input to wake.

5. **Performance optimization** — The SHM WSI path copies pixels via CPU. Investigate why the Intel driver crashes on external memory import and potentially fix it for zero-copy presentation.

## Files in This Handoff

```
handoff/
  README.md                          # This file
  patches/
    host/
      gfxstream-host-all.patch       # All gfxstream host changes (git diff)
      crosvm-all.patch               # All crosvm changes (git diff)
    guest/
      patch_resourcetracker.py       # Filter external image format info
      patch_usage_fix.py             # Ensure usage != 0
      patch_aspect_fix.py            # Use COLOR_BIT for subresource layout
      patch_force_sw_wsi.py          # Force SHM WSI path
  scripts/
    launch_cachyos.bat               # VM launch script
    test_zink_exact.c                # Reproduces Zink hang
    test_combo.c                     # Tests extension + pNext combinations
    test_narrow.c                    # Bisects which extension causes hang
    test_huge_chain.c                # Tests large pNext chains
    test_bigchain.c                  # Incremental pNext chain test
    test_inst_exts.c                 # Tests individual instance extensions
    test_dual_fd.c                   # Tests dual DRM fd scenario
    print_stypes.c                   # Prints VkStructureType numeric values
    intercept_features2.c            # LD_PRELOAD to log pNext chain
    intercept2.c                     # LD_PRELOAD to trace all Vulkan calls
```

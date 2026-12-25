# Shared Windows launcher for crosvm + WHPX + gfxstream Android VMs.
# Kept strictly ASCII + LF so Windows PowerShell 5.1 parses safely on any codepage.

function Resolve-LongAndroidEmuRoot {
    param([string]$ScriptRoot = $PSScriptRoot)
    return (Split-Path -Parent (Split-Path -Parent $ScriptRoot))
}

function Find-AdbExecutable {
    param([string]$RepoRoot)
    if ($env:ADB_EXE -and (Test-Path $env:ADB_EXE)) { return $env:ADB_EXE }
    $portableAdb = Join-Path $RepoRoot "bin\adb.exe"
    if (Test-Path $portableAdb) { return $portableAdb }
    $cmd = Get-Command adb.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @(
        (Join-Path $RepoRoot "toolchain\platform-tools\adb.exe"),
        (Join-Path $env:LOCALAPPDATA "Android\Sdk\platform-tools\adb.exe"),
        (Join-Path $env:USERPROFILE "AppData\Local\Android\Sdk\platform-tools\adb.exe")
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path $c)) { return $c }
    }
    return $null
}

function Enable-DpiAwareness {
    try {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class LaeDpi {
    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();
}
"@ -ErrorAction SilentlyContinue | Out-Null
        [LaeDpi]::SetProcessDPIAware() | Out-Null
    } catch {
        # Best-effort only
    }
}

function Invoke-LongAndroidVm {
    param(
        [Parameter(Mandatory = $true)][string]$ProfileName,
        [Parameter(Mandatory = $true)][string]$GuestDir,
        [Parameter(Mandatory = $true)][string]$InitrdPath,
        [Parameter(Mandatory = $true)][string]$DiskPath,
        [Parameter(Mandatory = $true)][string]$VendorPath,
        [Parameter(Mandatory = $true)][string]$KernelPath,
        [string]$SerialNo = "lae-android",
        [string]$DefaultLogName = "android",
        [int]$AdbPort = 6520,
        [int]$InstanceId = 0,
        [string]$KeymapPath = "",
        [switch]$DryRun
    )

    $ErrorActionPreference = "Continue"
    $repoRoot = Resolve-LongAndroidEmuRoot
    if (-not $DryRun -and -not (Test-Path "$env:SystemRoot\System32\winhvplatform.dll")) {
        [Console]::Error.WriteLine("[FATAL] Windows Hypervisor Platform (winhvplatform.dll) not found. Enable 'Windows Hypervisor Platform' in Windows Features and reboot.")
        exit 1002
    }
    $portableBin = Join-Path $repoRoot "bin\crosvm.exe"
    $bin = if ($env:CROSVM_BIN) {
        $env:CROSVM_BIN
    } elseif (Test-Path $portableBin) {
        $portableBin
    } else {
        Join-Path $repoRoot "build\crosvm-target\release\crosvm.exe"
    }
    $binDir = Split-Path -Parent $bin
    if ($binDir -and (Test-Path $binDir)) {
        if (-not $env:PATH.StartsWith("$binDir;", [System.StringComparison]::OrdinalIgnoreCase)) {
            $env:PATH = "$binDir;$env:PATH"
        }
        if (-not $env:ADB_VENDOR_KEYS) {
            $adbKey = Join-Path $binDir "adbkey"
            if (Test-Path $adbKey) {
                $env:ADB_VENDOR_KEYS = $adbKey
            }
        }
    }
    $logDir = if ($env:LOGDIR) { $env:LOGDIR } else { Join-Path $repoRoot ("logs\{0}" -f $DefaultLogName) }

    $env:ANGLE_DEFAULT_PLATFORM = if ($env:ANGLE_DEFAULT_PLATFORM) { $env:ANGLE_DEFAULT_PLATFORM } else { "vulkan" }
    $env:LAE_INSTANCE_ID = if ($env:LAE_INSTANCE_ID) { $env:LAE_INSTANCE_ID } else { "$InstanceId" }
    if ($KeymapPath) {
        $env:LAE_KEYMAP_PATH = $KeymapPath
    }
    if (-not $env:GFXSTREAM_SHADER_CACHE_PATH) {
        $env:GFXSTREAM_SHADER_CACHE_PATH = Join-Path $repoRoot "cache\shader_cache.bin"
    }
    New-Item -ItemType Directory -Force -Path (Split-Path $env:GFXSTREAM_SHADER_CACHE_PATH) | Out-Null

    if (-not $env:GFXSTREAM_ASG_BUFFER_MB) {
        $env:GFXSTREAM_ASG_BUFFER_MB = "4"
    }

    if (-not $env:CROSVM_WINDOW_CLOSE_CMD) {
        $adbExe = Find-AdbExecutable -RepoRoot $repoRoot
        if ($adbExe) {
            $env:CROSVM_WINDOW_CLOSE_CMD = ('"{0}" -s 127.0.0.1:{1} shell setprop sys.powerctl shutdown || ("{0}" disconnect 127.0.0.1:{1} >nul 2>&1 & "{0}" connect 127.0.0.1:{1} >nul 2>&1 & "{0}" -s 127.0.0.1:{1} shell setprop sys.powerctl shutdown)' -f $adbExe, $AdbPort)
        }
    }
    if (-not $env:CROSVM_WINDOW_CLOSE_TIMEOUT_SECS) {
        $env:CROSVM_WINDOW_CLOSE_TIMEOUT_SECS = "60"
    }

    $dw = if ($env:DISPLAY_W) { $env:DISPLAY_W } else { "1600" }
    $dh = if ($env:DISPLAY_H) { $env:DISPLAY_H } else { "900" }
    $dr = if ($env:DISPLAY_R) { $env:DISPLAY_R } else { "60" }
    $env:GFXSTREAM_VSYNC_HZ = $dr

    $cpus = if ($env:CPUS) { $env:CPUS } else { "4" }
    $noSmt = if ($env:LAE_NO_SMT -eq "0") { $false } else { $true }
    $logicalCount = [Environment]::ProcessorCount
    $cpuAffinity = ""
    if ($env:CPU_AFFINITY -and $env:CPU_AFFINITY -ne "none") {
        $cpuAffinity = $env:CPU_AFFINITY
    } elseif ($env:CPU_AFFINITY -eq "none" -or $env:LAE_PIN_CORES -eq "0") {
        $cpuAffinity = ""
    } elseif ($env:LAE_PIN_CORES -eq "1") {
        if ($logicalCount -ge ([int]$cpus * 2)) {
            $maxPhys = [Math]::Max(1, [Math]::Floor($logicalCount / 2))
            $pinCount = [Math]::Min([int]$cpus, $maxPhys)
            $pairs = @()
            for ($i = 0; $i -lt $pinCount; $i++) {
                $pairs += ("{0}={1}" -f $i, ($i * 2))
            }
            $cpuAffinity = ($pairs -join ":")
        }
    } elseif ($cpus -eq "4" -and $logicalCount -ge 8) {
        $cpuAffinity = "0=0:1=2:2=4:3=6"
    }
    $glTransport = if ($env:GLTRANSPORT) { $env:GLTRANSPORT } else { "virtio-gpu-asg" }
    $externalBlob = if ($env:EXTERNAL_BLOB) { $env:EXTERNAL_BLOB } else { "true" }
    $rendererFeatures = if ($env:RENDERER_FEATURES) { $env:RENDERER_FEATURES } else { "AsyncComposeSupport:enabled" }
    $memMb = if ($env:MEM_MB) { $env:MEM_MB } else { "8192" }
    $gpuCt = if ($env:GPU_CT) { $env:GPU_CT } else { "gfxstream-gles:gfxstream-vulkan:gfxstream-composer" }

    foreach ($req in @($bin, $KernelPath, $InitrdPath, $DiskPath, $VendorPath)) {
        if (-not (Test-Path $req)) {
            throw ("[FATAL] Missing required file: {0}" -f $req)
        }
    }

    $binDir = Split-Path -Parent $bin
    $gfxDll = Join-Path $repoRoot "build\gfxstream\gfxstream_backend.dll"
    $binGfxDll = Join-Path $binDir "gfxstream_backend.dll"
    if ((-not (Test-Path $binGfxDll)) -and (Test-Path $gfxDll)) {
        Copy-Item -Force $gfxDll $binGfxDll
    }

    New-Item -ItemType Directory -Force -Path $logDir | Out-Null

    $params = @(
        "console=ttyS0,115200", "loglevel=7", "printk.devkmsg=on", "audit=0", "no_timer_check",
        "clocksource=tsc", "tsc=reliable", "mitigations=off",
        "androidboot.hardware=cutf_cvm",
        "androidboot.selinux=permissive",
        "androidboot.slot_suffix=_a",
        "androidboot.force_normal_boot=1",
        "androidboot.console=ttyS0",
        "androidboot.serialno=$SerialNo",
        "androidboot.boot_devices=pci0000:00/0000:00:01.0",
        "androidboot.vbmeta.device_state=unlocked",
        "androidboot.verifiedbootstate=orange",
        "androidboot.fstab_suffix=cf.f2fs.cts",
        "androidboot.hardware.gltransport=$glTransport",
        "androidboot.qemu.gltransport.drawFlushInterval=10000",
        "androidboot.hardware.egl=emulation",
        "androidboot.hardware.vulkan=ranchu",
        "androidboot.hardware.gralloc=minigbm",
        "androidboot.hardware.hwcomposer=drm",
        "androidboot.cuttlefish_config_server_port=8300",
        "androidboot.vendor.apex.com.android.hardware.gatekeeper=com.android.hardware.gatekeeper.nonsecure",
        "androidboot.vendor.apex.com.android.hardware.graphics.composer=com.android.hardware.graphics.composer.drm_hwcomposer",
        "androidboot.vendor.apex.com.android.hardware.keymint=com.android.hardware.keymint.rust_nonsecure",
        "androidboot.vendor.apex.com.google.emulated.camera.provider.hal=com.google.emulated.camera.provider.hal",
        "kernel.vmw_vsock_virtio_transport_common.virtio_transport_max_vsock_pkt_buf_size=16384",
        "init=/init"
    ) -join " "

    if ($env:EXTRA_KPARAMS) {
        $params = "$params $($env:EXTRA_KPARAMS)"
    }

    $gpuArg = "backend=gfxstream,vulkan=true,context-types=$gpuCt,displays=[[mode=windowed[$dw,$dh],refresh-rate=$dr]]"
    if ($externalBlob -eq "true") {
        $gpuArg = "$gpuArg,external-blob=true"
    }
    if ($rendererFeatures) {
        $gpuArg = "$gpuArg,renderer-features=$rendererFeatures"
    }

    $logLevel = if ($env:CROSVM_LOG_LEVEL) { $env:CROSVM_LOG_LEVEL } else { "info" }
    $crosvmArgs = @(
        "--log-level", $logLevel, "run-mp",
        "--cpus", $cpus, "--mem", $memMb
    )
    if ($noSmt) {
        $crosvmArgs += "--no-smt"
    }
    if ($cpuAffinity) {
        $crosvmArgs += @("--cpu-affinity", $cpuAffinity)
    }
    $crosvmArgs += @(
        "--logs-directory", $logDir,
        "--serial", "type=stdout,hardware=serial,earlycon=true",
        "--input", "mouse[path=/dev/input/event0]",
        "--input", "multi-touch[path=/dev/input/event1,name=crosvm-touch]",
        "--gpu", $gpuArg,
        "--net-hostfwd", "tcp:127.0.0.1:$AdbPort-10.0.2.4:5555",
        "--rwdisk", "$DiskPath,pci-address=00:01.0",
        "--rwdisk", "$VendorPath,pci-address=00:02.0",
        "--initrd", $InitrdPath,
        "--params", $params,
        $KernelPath
    )

    Write-Host ("Starting {0} ({1} vCPU, {2}x{3}@{4}, {5} MiB, {6}), LOGDIR={7}" -f $ProfileName, $cpus, $dw, $dh, $dr, $memMb, $glTransport, $logDir)
    Write-Host ("ADB: adb connect 127.0.0.1:{0}" -f $AdbPort)

    if ($DryRun) {
        Write-Host ("DRY-RUN: {0} {1}" -f $bin, ($crosvmArgs -join " "))
        return
    }

    if (-not $env:LAE_PARENT_HWND) {
        Enable-DpiAwareness
    }
    & $bin @crosvmArgs
    $exitCode = $LASTEXITCODE
    exit $exitCode
}

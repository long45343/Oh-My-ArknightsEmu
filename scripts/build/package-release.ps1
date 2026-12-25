# Package a portable release distribution of Oh-My-ArknightsEmu.
# Kept strictly ASCII + LF so Windows PowerShell 5.1 parses safely on any codepage.
param(
    [string]$Version = "0.5.5",
    [string]$OutRoot = "",
    [switch]$IncludeImages,
    [string]$ImagesSource = "",
    [switch]$CreateArchive,
    [ValidateSet("7z", "zip")][string]$ArchiveFormat = "7z"
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if (-not $OutRoot) {
    $OutRoot = Join-Path $repoRoot "dist"
}
if (-not $ImagesSource) {
    $ImagesSource = Join-Path $repoRoot "dist\LongAndroidEmu-crDroid13-test\images"
}

$uiReleaseDir = Join-Path $repoRoot "ui\build\windows\x64\runner\Release"
$crosvmRelDir = Join-Path $repoRoot "build\crosvm-target\release"
$oldDistBin = Join-Path $repoRoot "dist\LongAndroidEmu-crDroid13-test\bin"
$readmeSrc = Join-Path $repoRoot "docs\release-readme-zh.txt"

$pkgName = if ($IncludeImages) {
    "Oh-My-ArknightsEmu-crDroid13-v$Version"
} else {
    "Oh-My-ArknightsEmu-Launcher-v$Version"
}
$pkgDir = Join-Path $OutRoot $pkgName

function Copy-RequiredFile {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination
    )
    if (-not (Test-Path $Source)) {
        throw "[FATAL] Missing required source file: $Source"
    }
    $destParent = Split-Path -Parent $Destination
    if ($destParent -and -not (Test-Path $destParent)) {
        New-Item -ItemType Directory -Force -Path $destParent | Out-Null
    }
    Copy-Item -Force -Path $Source -Destination $Destination
}

function Resolve-FirstExisting {
    param([string[]]$Candidates)
    foreach ($c in $Candidates) {
        if ($c -and (Test-Path $c)) {
            return $c
        }
    }
    return $null
}

Write-Host ("Packaging {0} -> {1}" -f $pkgName, $pkgDir)

if (Test-Path $pkgDir) {
    Write-Host "Cleaning previous staging directory..."
    Remove-Item -Recurse -Force -Path $pkgDir
}

$dirs = @(
    $pkgDir,
    (Join-Path $pkgDir "data"),
    (Join-Path $pkgDir "bin"),
    (Join-Path $pkgDir "bin\shell\sdk"),
    (Join-Path $pkgDir "profiles"),
    (Join-Path $pkgDir "scripts\launch"),
    (Join-Path $pkgDir "cache"),
    (Join-Path $pkgDir "logs"),
    (Join-Path $pkgDir "pictures"),
    (Join-Path $pkgDir "videos")
)
if ($IncludeImages) {
    $dirs += (Join-Path $pkgDir "images")
}
foreach ($d in $dirs) {
    New-Item -ItemType Directory -Force -Path $d | Out-Null
}

# 1. Flutter UI executable, engine DLL, and data directory
Copy-RequiredFile (Join-Path $uiReleaseDir "lae_ui.exe") (Join-Path $pkgDir "Oh-My-ArknightsEmu.exe")
Copy-RequiredFile (Join-Path $uiReleaseDir "flutter_windows.dll") (Join-Path $pkgDir "flutter_windows.dll")
$uiDataDir = Join-Path $uiReleaseDir "data"
if (-not (Test-Path $uiDataDir)) {
    throw "[FATAL] Missing UI data directory: $uiDataDir"
}
Copy-Item -Recurse -Force -Path (Join-Path $uiDataDir "*") -Destination (Join-Path $pkgDir "data")

# 2. VC++ runtime DLLs (copy to both root for UI and bin\ for crosvm)
$vcDlls = @("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll")
foreach ($dll in $vcDlls) {
    $src = Resolve-FirstExisting @(
        (Join-Path $oldDistBin $dll),
        (Join-Path $env:SystemRoot "System32\$dll")
    )
    if (-not $src) {
        throw "[FATAL] Missing VC++ runtime DLL: $dll"
    }
    Copy-RequiredFile $src (Join-Path $pkgDir $dll)
    Copy-RequiredFile $src (Join-Path $pkgDir "bin\$dll")
}

# 3. crosvm core, ANGLE/Vulkan, slirp, r8Brain (+ debug CRT required by r8Brain.dll), and MAA IPC
$crosvmBinFiles = @(
    "crosvm.exe",
    "crosvm.exe.manifest",
    "gfxstream_backend.dll",
    "libEGL.dll",
    "libGLESv2.dll",
    "d3dcompiler_47.dll",
    "vulkan-1.dll",
    "libslirp-0.dll",
    "r8Brain.dll",
    "ucrtbased.dll",
    "vcruntime140d.dll"
)
foreach ($f in $crosvmBinFiles) {
    Copy-RequiredFile (Join-Path $crosvmRelDir $f) (Join-Path $pkgDir "bin\$f")
}
Copy-RequiredFile (Join-Path $crosvmRelDir "shell\MuMuManager.exe") (Join-Path $pkgDir "bin\shell\MuMuManager.exe")
Copy-RequiredFile (Join-Path $crosvmRelDir "shell\sdk\external_renderer_ipc.dll") (Join-Path $pkgDir "bin\shell\sdk\external_renderer_ipc.dll")

# 4. ADB + bundled test key
$adbCmdDir = ""
$adbCmd = Get-Command adb.exe -ErrorAction SilentlyContinue
if ($adbCmd) {
    $adbCmdDir = Split-Path -Parent $adbCmd.Source
}
$adbFiles = @("adb.exe", "AdbWinApi.dll", "AdbWinUsbApi.dll")
foreach ($f in $adbFiles) {
    $adbCmdCandidate = if ($adbCmdDir) { Join-Path $adbCmdDir $f } else { "" }
    $src = Resolve-FirstExisting @(
        (Join-Path $oldDistBin $f),
        (Join-Path $repoRoot "toolchain\platform-tools\$f"),
        $adbCmdCandidate
    )
    if (-not $src) {
        throw "[FATAL] Missing ADB file: $f"
    }
    Copy-RequiredFile $src (Join-Path $pkgDir "bin\$f")
}
$adbKeySrc = Resolve-FirstExisting @(
    (Join-Path $oldDistBin "adbkey"),
    (Join-Path $repoRoot "toolchain\platform-tools\adbkey")
)
if (-not $adbKeySrc) {
    throw "[FATAL] Missing required ADB key: adbkey"
}
Copy-RequiredFile $adbKeySrc (Join-Path $pkgDir "bin\adbkey")

# 5. Profiles and launch scripts
Copy-RequiredFile (Join-Path $repoRoot "profiles\arknights.json") (Join-Path $pkgDir "profiles\arknights.json")
Copy-RequiredFile (Join-Path $repoRoot "scripts\launch\common.ps1") (Join-Path $pkgDir "scripts\launch\common.ps1")
Copy-RequiredFile (Join-Path $repoRoot "scripts\launch\launch-crdroid13.ps1") (Join-Path $pkgDir "scripts\launch\launch-crdroid13.ps1")

# 6. Chinese README written as UTF-8 with BOM + CRLF using ASCII-escaped filename
if (-not (Test-Path $readmeSrc)) {
    throw "[FATAL] Missing release readme source: $readmeSrc"
}
$readmeName = (([char]0x4F7F, [char]0x7528, [char]0x8BF4, [char]0x660E) -join "") + ".txt"
$readmeText = [System.IO.File]::ReadAllText($readmeSrc, [System.Text.UTF8Encoding]::new($false))
$readmeText = ($readmeText -replace "\r?\n", "`r`n")
$utf8Bom = [System.Text.UTF8Encoding]::new($true)
[System.IO.File]::WriteAllText((Join-Path $pkgDir $readmeName), $readmeText, $utf8Bom)

# 7. Optional full system images
if ($IncludeImages) {
    Write-Host ("Copying crDroid 13.1 images from {0} ..." -f $ImagesSource)
    $imageFiles = @("disk.qcow2", "vendor.img", "initrd.cpio", "kernel")
    foreach ($img in $imageFiles) {
        Copy-RequiredFile (Join-Path $ImagesSource $img) (Join-Path $pkgDir "images\$img")
    }
}

# 8. Built-in sanity verification
$junk = Get-ChildItem -Path $pkgDir -Recurse -File | Where-Object { $_.Extension -in @(".pdb", ".lib") }
if ($junk) {
    throw ("[FATAL] Unexpected debug/lib files found in package: {0}" -f ($junk.FullName -join ", "))
}

if ($IncludeImages) {
    Write-Host "Running packaged launch-crdroid13.ps1 -DryRun verification..."
    $dryScript = Join-Path $pkgDir "scripts\launch\launch-crdroid13.ps1"
    $dryOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $dryScript -DryRun 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw ("[FATAL] Packaged dry-run failed with exit code {0}:`n{1}" -f $LASTEXITCODE, ($dryOut -join "`n"))
    }
    $dryText = ($dryOut -join "`n")
    $expectedBin = Join-Path $pkgDir "bin\crosvm.exe"
    $expectedDisk = Join-Path $pkgDir "images\disk.qcow2"
    if ($dryText -notlike "*$expectedBin*") {
        throw ("[FATAL] Dry-run did not resolve portable crosvm.exe ({0}):`n{1}" -f $expectedBin, $dryText)
    }
    if ($dryText -notlike "*$expectedDisk*") {
        throw ("[FATAL] Dry-run did not resolve portable disk.qcow2 ({0}):`n{1}" -f $expectedDisk, $dryText)
    }
    Write-Host "Dry-run OK: resolved portable bin\crosvm.exe and images\disk.qcow2."
}

$totalBytes = (Get-ChildItem -Path $pkgDir -Recurse -File | Measure-Object -Property Length -Sum).Sum
Write-Host ("Staged package size: {0:N2} MB ({1} bytes)" -f ($totalBytes / 1MB), $totalBytes)

# 9. Optional compression via bundled 7-Zip
if ($CreateArchive) {
    $sevenZip = Join-Path $repoRoot "toolchain\7z\7z.exe"
    if (-not (Test-Path $sevenZip)) {
        throw "[FATAL] 7-Zip not found at $sevenZip"
    }
    $archivePath = Join-Path $OutRoot ("{0}.{1}" -f $pkgName, $ArchiveFormat)
    if (Test-Path $archivePath) {
        Remove-Item -Force -Path $archivePath
    }
    Write-Host ("Compressing {0} -> {1} ..." -f $pkgDir, $archivePath)
    if ($ArchiveFormat -eq "7z") {
        & $sevenZip a -t7z -mx=5 -mmt=on $archivePath $pkgDir
    } else {
        & $sevenZip a -tzip -mx=5 -mmt=on $archivePath $pkgDir
    }
    if ($LASTEXITCODE -ne 0) {
        throw "[FATAL] 7-Zip compression failed with exit code $LASTEXITCODE"
    }
    $archSize = (Get-Item $archivePath).Length
    Write-Host ("Archive created: {0} ({1:N2} MB)" -f $archivePath, ($archSize / 1MB))
}

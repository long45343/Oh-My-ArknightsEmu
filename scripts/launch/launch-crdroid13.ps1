# Launch crDroid 13.1 (Android 17 Tablet + DigitalisX64) VM via crosvm + WHPX + gfxstream.
param(
    [string]$GuestDir,
    [int]$AdbPort = 6520,
    [switch]$DryRun
)

. (Join-Path $PSScriptRoot "common.ps1")
$repoRoot = Resolve-LongAndroidEmuRoot
if (-not $GuestDir) {
    $GuestDir = if ($env:GUEST_DIR) { $env:GUEST_DIR } else { Join-Path $repoRoot "guest\crdroid13" }
}

Invoke-LongAndroidVm `
    -ProfileName "crDroid 13.1 Tablet (DigitalisX64)" `
    -GuestDir $GuestDir `
    -KernelPath (Join-Path $GuestDir "unpack\boot\kernel") `
    -InitrdPath (Join-Path $GuestDir "unpack\initrd_crdroid13.cpio") `
    -DiskPath (Join-Path $GuestDir "crdroid13-disk.img") `
    -VendorPath (Join-Path $GuestDir "vendor_crdroid13.img") `
    -SerialNo "crdroid13tab" `
    -DefaultLogName "crdroid13" `
    -AdbPort $AdbPort `
    -DryRun:$DryRun

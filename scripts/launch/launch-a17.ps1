# Launch Android 17 (Cuttlefish + DigitalisX64) VM via crosvm + WHPX + gfxstream.
param(
    [string]$GuestDir,
    [int]$AdbPort = 6520,
    [switch]$DryRun
)

. (Join-Path $PSScriptRoot "common.ps1")
$repoRoot = Resolve-LongAndroidEmuRoot
if (-not $GuestDir) {
    $GuestDir = if ($env:GUEST_DIR) { $env:GUEST_DIR } else { Join-Path $repoRoot "guest\android17" }
}

Invoke-LongAndroidVm `
    -ProfileName "Android 17 (Cuttlefish + DigitalisX64)" `
    -GuestDir $GuestDir `
    -KernelPath (Join-Path $GuestDir "unpack\boot\kernel") `
    -InitrdPath (Join-Path $GuestDir "unpack\initrd_a17.cpio") `
    -DiskPath (Join-Path $GuestDir "cf-disk17.img") `
    -VendorPath (Join-Path $GuestDir "vendor17.img") `
    -SerialNo "cf16968706" `
    -DefaultLogName "a17-digitalis" `
    -AdbPort $AdbPort `
    -DryRun:$DryRun

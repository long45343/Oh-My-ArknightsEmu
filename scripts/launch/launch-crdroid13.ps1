# Launch crDroid 13.1 (Android 17 Tablet + DigitalisX64) VM via crosvm + WHPX + gfxstream.
param(
    [string]$GuestDir,
    [int]$AdbPort = 6520,
    [switch]$DryRun
)

. (Join-Path $PSScriptRoot "common.ps1")
$repoRoot = Resolve-LongAndroidEmuRoot

$usePortable = $false
if (-not $GuestDir -and -not $env:GUEST_DIR) {
    $devGuest = Join-Path $repoRoot "guest\crdroid13"
    $portableImages = Join-Path $repoRoot "images"
    if ((Test-Path (Join-Path $devGuest "crdroid13-disk.qcow2")) -or (Test-Path (Join-Path $devGuest "crdroid13-disk.img"))) {
        $GuestDir = $devGuest
    } elseif (Test-Path $portableImages) {
        $GuestDir = $portableImages
        $usePortable = $true
    } else {
        $GuestDir = $devGuest
    }
} elseif (-not $GuestDir) {
    $GuestDir = $env:GUEST_DIR
}

if ($usePortable) {
    $qcow2Disk = Join-Path $GuestDir "disk.qcow2"
    $diskFile = if (Test-Path $qcow2Disk) { $qcow2Disk } else { Join-Path $GuestDir "disk.img" }
    $kernelFile = Join-Path $GuestDir "kernel"
    $initrdFile = Join-Path $GuestDir "initrd.cpio"
    $vendorFile = Join-Path $GuestDir "vendor.img"
} else {
    $devQcow2 = Join-Path $GuestDir "crdroid13-disk.qcow2"
    $diskFile = if (Test-Path $devQcow2) { $devQcow2 } else { Join-Path $GuestDir "crdroid13-disk.img" }
    $kernelFile = Join-Path $GuestDir "unpack\boot\kernel"
    $initrdFile = Join-Path $GuestDir "unpack\initrd_crdroid13.cpio"
    $vendorFile = Join-Path $GuestDir "vendor_crdroid13.img"
}

Invoke-LongAndroidVm `
    -ProfileName "crDroid 13.1 Tablet (DigitalisX64)" `
    -GuestDir $GuestDir `
    -KernelPath $kernelFile `
    -InitrdPath $initrdFile `
    -DiskPath $diskFile `
    -VendorPath $vendorFile `
    -SerialNo "crdroid13tab" `
    -DefaultLogName "crdroid13" `
    -AdbPort $AdbPort `
    -DryRun:$DryRun

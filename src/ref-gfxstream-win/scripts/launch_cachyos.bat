@echo off
REM Launch CachyOS from installed disk via crosvm run-mp

set CROSVM=C:\Users\charlesmiller\Development\crosvm-project\crosvm\target\release\crosvm.exe
set VM_DIR=C:\Users\charlesmiller\Development\crosvm-project\vm
set GFXSTREAM_DIR=C:\Users\charlesmiller\Development\crosvm-project\gfxstream-build
set DISK=%VM_DIR%\disk.img
set LOGS=C:\Users\charlesmiller\Development\crosvm-project\logs

set PATH=%VM_DIR%;%GFXSTREAM_DIR%;C:\Users\charlesmiller\Development\crosvm-project\crosvm\target\release;C:\Users\charlesmiller\Development\crosvm-project\crosvm\target\release\deps;C:\msys64\ucrt64\bin;%PATH%

if not exist "%LOGS%" mkdir "%LOGS%"

echo Starting CachyOS from installed disk...
echo.

%CROSVM% --log-level info run-mp ^
  --logs-directory "%LOGS%" ^
  --mem 8192 ^
  --cpus 4 ^
  --gpu "backend=gfxstream,vulkan=true,wsi=vk" ^
  --display-window-keyboard ^
  --display-window-mouse ^
  --rwdisk "%DISK%" ^
  --initrd "%VM_DIR%\initramfs-installed.img" ^
  --params "root=/dev/vda3 rw rootwait console=ttyS0,115200 module_blacklist=pcspkr" ^
  --serial "hardware=serial,type=stdout,num=1,console=true" ^
  --host-guid "crosvm-cachyos-01" ^
  "%VM_DIR%\vmlinuz-installed"

echo.
echo crosvm exited with code %errorlevel%
pause

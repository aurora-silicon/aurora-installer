@echo off
rem Makes the startup choices setup runs with, from nothing. Run it in any
rem Windows or Windows PE:  make-setup-bcd.cmd OUTPUT\BCD
setlocal EnableExtensions
set STORE=%~1
if "%STORE%"=="" (echo usage: make-setup-bcd.cmd OUTPUT\BCD & exit /b 2)
set SETUP={6b0d3c4e-7a52-4f0e-9c5b-41555257494e}
bcdedit /createstore "%STORE%" || exit /b 1
for %%c in (
  "/create {ramdiskoptions} /d Aurora"
  "/set {ramdiskoptions} ramdisksdidevice boot"
  "/set {ramdiskoptions} ramdisksdipath \boot\boot.sdi"
  "/create %SETUP% /d Aurora-Windows-setup /application osloader"
  "/set %SETUP% device ramdisk=[boot]\sources\boot.wim,{ramdiskoptions}"
  "/set %SETUP% osdevice ramdisk=[boot]\sources\boot.wim,{ramdiskoptions}"
  "/set %SETUP% path \windows\system32\boot\winload.efi"
  "/set %SETUP% systemroot \windows"
  "/set %SETUP% detecthal yes"
  "/set %SETUP% winpe yes"
  "/set %SETUP% testsigning on"
  "/set %SETUP% recoveryenabled no"
  "/create {bootmgr} /d Aurora"
  "/set {bootmgr} device boot"
  "/set {bootmgr} timeout 0"
  "/set {bootmgr} default %SETUP%"
  "/set {bootmgr} displayorder %SETUP%"
) do bcdedit /store "%STORE%" %%~c || exit /b 1
exit /b 0

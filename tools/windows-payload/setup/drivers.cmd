@echo off
rem Runs once, before Windows' welcome pages, so the keyboard, trackpad and
rem Wi-Fi work there. A failure here never stops Windows Setup.
setlocal EnableExtensions EnableDelayedExpansion
cd /d C:\AuroraSetup
set LOG=C:\AuroraSetup\drivers.log
> %LOG% echo [%DATE% %TIME%] Aurora drivers
if exist C:\AuroraSetup\target.cmd call C:\AuroraSetup\target.cmd
reg import certificate.reg >> %LOG% 2>&1
rem This Mac's own firmware, which Aurora Installer put on its startup partition.
if exist firmware.ps1 call :stage_firmware
pnputil /add-driver C:\AuroraSetup\drivers\*.inf /subdirs /install >> %LOG% 2>&1
if exist C:\AuroraSetup\drivers\AppleCpuFreqPep\Install-AppleCpuFreqPep.ps1 (
  powershell -NoProfile -ExecutionPolicy Bypass -File C:\AuroraSetup\drivers\AppleCpuFreqPep\Install-AppleCpuFreqPep.ps1 -PackageDir C:\AuroraSetup\drivers\AppleCpuFreqPep >> %LOG% 2>&1
)
>> %LOG% echo [%DATE% %TIME%] Finished
exit /b 0

:stage_firmware
if not defined AURORA_ESP_VOLUME (
  powershell -NoProfile -ExecutionPolicy Bypass -File firmware.ps1 -AutoProvisionCentauriHash >> %LOG% 2>&1
  exit /b 0
)
set ESP_DRV=
for %%l in (E F G H I J K L M N O P Q R S T U V W X Y Z) do if not defined ESP_DRV if not exist %%l:\ set ESP_DRV=%%l:
if not defined ESP_DRV (
  >> %LOG% echo WARNING: no free drive letter E..Z for %AURORA_ESP_VOLUME%; falling back to default firmware staging
  powershell -NoProfile -ExecutionPolicy Bypass -File firmware.ps1 -AutoProvisionCentauriHash >> %LOG% 2>&1
  exit /b 0
)
mountvol %ESP_DRV% %AURORA_ESP_VOLUME% >> %LOG% 2>&1
if errorlevel 1 (
  >> %LOG% echo WARNING: mountvol %ESP_DRV% %AURORA_ESP_VOLUME% failed; falling back to default firmware staging
  powershell -NoProfile -ExecutionPolicy Bypass -File firmware.ps1 -AutoProvisionCentauriHash >> %LOG% 2>&1
  exit /b 0
)
powershell -NoProfile -ExecutionPolicy Bypass -File firmware.ps1 -VendorFwDir %ESP_DRV%\vendorfw -AutoProvisionCentauriHash >> %LOG% 2>&1
mountvol %ESP_DRV% /D >> %LOG% 2>&1
exit /b 0

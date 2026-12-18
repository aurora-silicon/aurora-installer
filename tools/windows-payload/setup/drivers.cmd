@echo off
rem Runs once, before Windows' welcome pages, so the keyboard, trackpad and
rem Wi-Fi work there. A failure here never stops Windows Setup.
cd /d C:\AuroraSetup
set LOG=C:\AuroraSetup\drivers.log
> %LOG% echo [%DATE% %TIME%] Aurora drivers
reg import certificate.reg >> %LOG% 2>&1
rem This Mac's own firmware, which Aurora Installer put on its startup partition.
if exist firmware.ps1 powershell -NoProfile -ExecutionPolicy Bypass -File firmware.ps1 >> %LOG% 2>&1
pnputil /add-driver C:\AuroraSetup\drivers\*.inf /subdirs /install >> %LOG% 2>&1
>> %LOG% echo [%DATE% %TIME%] Finished
exit /b 0

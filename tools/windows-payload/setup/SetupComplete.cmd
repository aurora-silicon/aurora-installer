@echo off
rem Runs once, when Windows Setup has finished. Removes the setup files, which
rem hold a copy of Windows; the startup files beside them stay.
setlocal EnableExtensions
set LOG=C:\AuroraSetup\drivers.log
>> %LOG% echo [%DATE% %TIME%] Setup complete
if exist C:\AuroraSetup\drivers-after-setup pnputil /add-driver C:\AuroraSetup\drivers-after-setup\*.inf /subdirs /install >> %LOG% 2>&1
if exist C:\AuroraSetup\drivers-after-setup\AppleCpuFreqPep\Install-AppleCpuFreqPep.ps1 (
  powershell -NoProfile -ExecutionPolicy Bypass -File C:\AuroraSetup\drivers-after-setup\AppleCpuFreqPep\Install-AppleCpuFreqPep.ps1 -PackageDir C:\AuroraSetup\drivers-after-setup\AppleCpuFreqPep >> %LOG% 2>&1
)
if not exist C:\AuroraSetup\target.cmd (
  >> %LOG% echo WARNING: C:\AuroraSetup\target.cmd missing; skipping setup partition cleanup
  exit /b 0
)
call C:\AuroraSetup\target.cmd
if not defined AURORA_SETUP_VOLUME (
  >> %LOG% echo WARNING: AURORA_SETUP_VOLUME not set; skipping setup partition cleanup
  exit /b 0
)
set FREE=
for %%l in (S T U V W Y Z E F G H I J K L M N O P Q R X) do if not defined FREE if not exist %%l:\ set FREE=%%l:
if not defined FREE (
  >> %LOG% echo WARNING: no free drive letter available; skipping setup partition cleanup
  exit /b 0
)
mountvol %FREE% %AURORA_SETUP_VOLUME% >> %LOG% 2>&1
if errorlevel 1 (
  >> %LOG% echo WARNING: mountvol %FREE% %AURORA_SETUP_VOLUME% failed; skipping setup partition cleanup
  exit /b 0
)
if exist %FREE%\aurora\target.cmd (
  rd /s /q %FREE%\sources %FREE%\boot >> %LOG% 2>&1
  rd /s /q %FREE%\aurora >> %LOG% 2>&1
)
mountvol %FREE% /D >> %LOG% 2>&1
exit /b 0

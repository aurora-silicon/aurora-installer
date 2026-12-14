@echo off
rem Installs Windows on the partition Aurora Installer made for it, then
rem restarts into Windows. Windows Setup's own image runs this from memory.
setlocal EnableExtensions EnableDelayedExpansion
title Aurora Windows setup
set LOG=X:\aurora\setup.log
> %LOG% echo Aurora Windows setup
echo.
echo   Installing Windows. This takes about 10 minutes.
echo   Keep the lid open and the charger connected.
echo.
cmd /c X:\aurora\install.cmd
set RESULT=%ERRORLEVEL%
if exist S:\aurora\target.cmd copy /y %LOG% S:\aurora\setup.log >nul
mountvol S: /D >nul 2>&1
mountvol W: /D >nul 2>&1
rem A restart, never a held power button: it writes everything out first.
if "%RESULT%"=="0" (
  if exist X:\aurora\shutdown.tag (wpeutil shutdown) else (wpeutil reboot)
  exit /b 0
)
color 4F
echo.
echo   Windows was not installed. macOS and your files are unchanged.
echo.
type X:\aurora\reason.txt
echo.
echo   To go back to macOS: type  exit  and press Return, then hold the power
echo   button as the Mac starts and choose macOS. The log is on the Windows
echo   setup partition: aurora\setup.log
echo.
if exist X:\aurora\shutdown.tag wpeutil shutdown
cmd /k
wpeutil shutdown

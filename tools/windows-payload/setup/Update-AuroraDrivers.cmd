@echo off
rem One-click entrypoint for Aurora Silicon Windows 11 ARM64 driver updates.
rem Runs live zero-reboot updates by default; pass -IncludeBootCritical for
rem boot-critical storage/PEP/HAL packages (reboot required), or -Mode VerifyOnly.
setlocal EnableExtensions
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Update-AuroraDrivers.ps1" %*
exit /b %ERRORLEVEL%

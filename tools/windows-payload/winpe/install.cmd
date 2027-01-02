@echo off
rem The only writes: the Windows partition named in target.cmd (W:) and the
rem setup partition this image started from (S:). Both are found by their
rem partition IDs, which the installer recorded when it made them.
setlocal EnableExtensions EnableDelayedExpansion
set LOG=X:\aurora\setup.log
> X:\aurora\reason.txt echo   Setup stopped early.
call X:\aurora\driver.cmd

call :step "Starting"
wpeinit >> %LOG% 2>&1
reg import X:\aurora\certificate.reg >> %LOG% 2>&1
for /r X:\aurora\storage %%i in (*.inf) do (
  drvload "%%i" >> %LOG% 2>&1
  if errorlevel 1 (call :stop "The storage driver did not load." & exit /b 1)
)

call :step "Finding the setup partition"
set SETUP_VOL=
for /l %%n in (1,1,600) do if not defined SETUP_VOL (
  for /f "tokens=1" %%v in ('mountvol ^| find "\\?\Volume{"') do if not defined SETUP_VOL call :trysetup %%v
)
if not defined SETUP_VOL (call :stop "The setup partition was not found." & exit /b 1)
call S:\aurora\target.cmd
if /i not "%SETUP_VOL%"=="%AURORA_SETUP_VOLUME%" (call :stop "This is not the setup partition the installer made." & exit /b 1)
if not defined AURORA_WINDOWS_VOLUME (call :stop "The Windows partition is not named." & exit /b 1)
if /i "%AURORA_WINDOWS_VOLUME%"=="%AURORA_SETUP_VOLUME%" (call :stop "The Windows partition is not named." & exit /b 1)

call :step "Checking the Windows partition"
set LETTER=
for /f "tokens=1" %%v in ('mountvol ^| find "\"') do (
  if defined NEXT (set LETTER=%%v& set NEXT=)
  if /i "%%v"=="%AURORA_WINDOWS_VOLUME%" set NEXT=1
)
if defined LETTER if "!LETTER:~1!"==":\" mountvol !LETTER! /D >> %LOG% 2>&1
mountvol W: %AURORA_WINDOWS_VOLUME% >> %LOG% 2>&1
if errorlevel 1 (call :stop "The Windows partition was not found." & exit /b 1)
rem The installer leaves it blank. Anything readable on it is refused, unless
rem an earlier run of this same setup put it there.
fsutil fsinfo volumeinfo W: > X:\aurora\volume.txt 2>&1
if not errorlevel 1 if not exist S:\aurora\started (
  type X:\aurora\volume.txt >> %LOG%
  call :stop "The Windows partition is not empty."
  exit /b 1
)
> S:\aurora\started echo %AURORA_WINDOWS_VOLUME%

call :step "Formatting the Windows partition"
format W: /FS:NTFS /A:4096 /Q /V:Windows /Y >> %LOG% 2>&1
if errorlevel 1 (call :stop "The Windows partition could not be formatted." & exit /b 1)

call :step "Copying Windows"
Dism /English /Apply-Image /ImageFile:S:\sources\install.swm /SWMFile:S:\sources\install*.swm /Index:%AURORA_WINDOWS_INDEX% /ApplyDir:W:\ /CheckIntegrity
if errorlevel 1 (type X:\windows\Logs\DISM\dism.log >> %LOG% & call :stop "Windows could not be copied." & exit /b 1)

call :step "Adding the storage driver"
Dism /English /Image:W:\ /Add-Driver /Driver:X:\aurora\storage /Recurse /ForceUnsigned >> %LOG% 2>&1
if errorlevel 1 (call :stop "The storage driver could not be added." & exit /b 1)
if exist "X:\aurora\storage\%AURORA_STORAGE_FILE%" (
  copy /y "X:\aurora\storage\%AURORA_STORAGE_FILE%" W:\Windows\System32\drivers\ >> %LOG% 2>&1
) else (
  for /r X:\aurora\storage %%f in (%AURORA_STORAGE_FILE%) do copy /y "%%f" W:\Windows\System32\drivers\%AURORA_STORAGE_FILE% >> %LOG% 2>&1
)
if errorlevel 1 (call :stop "The storage driver could not be added." & exit /b 1)
if not exist "W:\Windows\System32\drivers\%AURORA_STORAGE_FILE%" (call :stop "The storage driver could not be added." & exit /b 1)

if exist X:\aurora\halext (
  call :step "Adding the HAL extension"
  Dism /English /Image:W:\ /Add-Driver /Driver:X:\aurora\halext /Recurse /ForceUnsigned >> %LOG% 2>&1
  if errorlevel 1 (call :stop "The HAL extension could not be added." & exit /b 1)
  if exist X:\aurora\halext\HalExtAppleInterruptController.dll (
    copy /y X:\aurora\halext\HalExtAppleInterruptController.dll W:\Windows\System32\ >> %LOG% 2>&1
  ) else (
    for /r X:\aurora\halext %%f in (HalExtAppleInterruptController.dll) do copy /y "%%f" W:\Windows\System32\HalExtAppleInterruptController.dll >> %LOG% 2>&1
  )
  if errorlevel 1 (call :stop "The HAL extension could not be copied." & exit /b 1)
  if not exist W:\Windows\System32\HalExtAppleInterruptController.dll (call :stop "The HAL extension could not be copied." & exit /b 1)
)

if exist X:\aurora\pep (
  call :step "Adding the CPU frequency PEP driver"
  Dism /English /Image:W:\ /Add-Driver /Driver:X:\aurora\pep /Recurse /ForceUnsigned >> %LOG% 2>&1
  if errorlevel 1 (call :stop "The CPU frequency PEP driver could not be added." & exit /b 1)
  rem Primitive INF with PnpLockdown=1 already locks W:\Windows\System32\drivers\AppleCpuFreqPep.sys
  rem to TrustedInstaller when DISM copies it; only copy manually if DISM did not place the file.
  if not exist W:\Windows\System32\drivers\AppleCpuFreqPep.sys (
    if exist X:\aurora\pep\AppleCpuFreqPep.sys (
      copy /y X:\aurora\pep\AppleCpuFreqPep.sys W:\Windows\System32\drivers\ >> %LOG% 2>&1
    ) else (
      for /r X:\aurora\pep %%f in (AppleCpuFreqPep.sys) do copy /y "%%f" W:\Windows\System32\drivers\AppleCpuFreqPep.sys >> %LOG% 2>&1
    )
    if errorlevel 1 (call :stop "The CPU frequency PEP driver could not be copied." & exit /b 1)
  )
  if not exist W:\Windows\System32\drivers\AppleCpuFreqPep.sys (call :stop "The CPU frequency PEP driver could not be copied." & exit /b 1)
)

reg load HKLM\NEWSYS W:\Windows\System32\config\SYSTEM >> %LOG% 2>&1
if errorlevel 1 (call :stop "The new Windows could not be set up." & exit /b 1)
set CS_VAL=
for /f "tokens=3" %%S in ('reg query HKLM\NEWSYS\Select /v Default 2^>nul') do (
  set /a CS_VAL=%%S
)
if not defined CS_VAL (
  reg unload HKLM\NEWSYS >> %LOG% 2>&1
  call :stop "The new Windows control set could not be found."
  exit /b 1
)
set CS_PAD=00!CS_VAL!
set CS=ControlSet!CS_PAD:~-3!
>> %LOG% echo Offline control set: %CS%
rem Windows starts from this disk before Plug and Play can look for a driver,
rem so the driver is bound to the disk controller here.
set SERVICE=HKLM\NEWSYS\%CS%\Services\%AURORA_STORAGE_SERVICE%
set DEVICE=HKLM\NEWSYS\%CS%\Enum\ACPI\%AURORA_STORAGE_ID%\0
set CRITICAL=HKLM\NEWSYS\%CS%\Control\CriticalDeviceDatabase\acpi#%AURORA_STORAGE_ID%
set CLASS={4d36e97b-e325-11ce-bfc1-08002be10318}
set BOUND=1
set HAL_BOUND=1
set PEP_BOUND=1
reg query %SERVICE% /v Start | find "0x0" >nul || set BOUND=
call :set %SERVICE% ImagePath REG_EXPAND_SZ "\SystemRoot\System32\drivers\%AURORA_STORAGE_FILE%"
call :set %DEVICE% Service REG_SZ %AURORA_STORAGE_SERVICE%
call :set %DEVICE% ClassGUID REG_SZ %CLASS%
call :set %DEVICE% Class REG_SZ SCSIAdapter
call :set %DEVICE% HardwareID REG_MULTI_SZ "ACPI\%AURORA_STORAGE_ID%\0*%AURORA_STORAGE_ID%"
call :set %DEVICE% ConfigFlags REG_DWORD 0
call :set %CRITICAL% Service REG_SZ %AURORA_STORAGE_SERVICE%
call :set %CRITICAL% ClassGUID REG_SZ %CLASS%
rem Windows sees the whole disk: it gives macOS's partitions no letters.
call :set HKLM\NEWSYS\%CS%\Services\mountmgr NoAutoMount REG_DWORD 1
if exist X:\aurora\halext (
  call :sethal "HKLM\NEWSYS\%CS%\Control\OSExtensionDatabase\VEN_APPL&DEV_0008" HALExtension REG_SZ HalExtAppleInterruptController.dll
)
if exist X:\aurora\pep (
  set PEP_SVC=HKLM\NEWSYS\%CS%\Services\AppleCpuFreqPep
  call :setpep !PEP_SVC! DisplayName REG_SZ "Apple Silicon CPU Frequency and Power Management PEP"
  call :setpep !PEP_SVC! ImagePath REG_EXPAND_SZ "\SystemRoot\System32\drivers\AppleCpuFreqPep.sys"
  call :setpep !PEP_SVC! Group REG_SZ Base
  call :setpep !PEP_SVC! Type REG_DWORD 1
  call :setpep !PEP_SVC! Start REG_DWORD 0
  call :setpep !PEP_SVC! ErrorControl REG_DWORD 1
)
reg unload HKLM\NEWSYS >> %LOG% 2>&1 || set BOUND=
if not defined BOUND (call :stop "The storage driver could not be set to start with Windows." & exit /b 1)
if not defined HAL_BOUND (call :stop "The HAL extension could not be configured." & exit /b 1)
if not defined PEP_BOUND (call :stop "The CPU frequency PEP driver could not be configured." & exit /b 1)

call :step "Copying the Aurora drivers"
robocopy S:\aurora\windows W:\AuroraSetup /e /r:1 /w:1 /np /nfl /ndl >> %LOG% 2>&1
if errorlevel 8 (call :stop "The drivers could not be copied." & exit /b 1)
copy /y S:\aurora\target.cmd W:\AuroraSetup\ >> %LOG% 2>&1
copy /y X:\aurora\certificate.reg W:\AuroraSetup\ >> %LOG% 2>&1
md W:\Windows\Panther W:\Windows\Setup\Scripts >nul 2>&1
copy /y W:\AuroraSetup\unattend.xml W:\Windows\Panther\unattend.xml >> %LOG% 2>&1
if errorlevel 1 (call :stop "The first start could not be prepared." & exit /b 1)
copy /y W:\AuroraSetup\SetupComplete.cmd W:\Windows\Setup\Scripts\ >> %LOG% 2>&1
if errorlevel 1 (call :stop "The first start could not be prepared." & exit /b 1)

call :step "Making Windows start"
rem Until bcdboot finishes, a restart must run this setup again.
set BCD=S:\EFI\Microsoft\Boot\BCD
if not exist S:\aurora\BCD.setup copy /y %BCD% S:\aurora\BCD.setup >> %LOG% 2>&1
attrib -r -h -s %BCD% >> %LOG% 2>&1
del /f /q /a %BCD% %BCD%.LOG %BCD%.LOG1 %BCD%.LOG2 >> %LOG% 2>&1
bcdboot W:\Windows /s S: /f UEFI >> %LOG% 2>&1
if not errorlevel 1 bcdedit /store %BCD% /set {default} testsigning on >> %LOG% 2>&1
if errorlevel 1 (
  copy /y S:\aurora\BCD.setup %BCD% >> %LOG% 2>&1
  call :stop "Windows could not be made to start."
  exit /b 1
)
bcdedit /store %BCD% /enum all >> %LOG% 2>&1
> S:\aurora\installed echo ok
call :step "Done. Restarting into Windows"
exit /b 0

:trysetup
mountvol S: %1 >nul 2>&1
if not exist S:\aurora\target.cmd (
  mountvol S: /D >nul 2>&1
  exit /b 0
)
set SETUP_VOL=%1
exit /b 0

:set
reg add %1 /v %2 /t %3 /d %4 /f >> %LOG% 2>&1 || set BOUND=
exit /b 0

:sethal
reg add %1 /v %2 /t %3 /d %4 /f >> %LOG% 2>&1 || set HAL_BOUND=
exit /b 0

:setpep
reg add %1 /v %2 /t %3 /d %4 /f >> %LOG% 2>&1 || set PEP_BOUND=
exit /b 0

:step
echo   %~1...
>> %LOG% echo [%TIME%] %~1
exit /b 0

:stop
>> %LOG% echo STOPPED: %~1
> X:\aurora\reason.txt echo   %~1
exit /b 1

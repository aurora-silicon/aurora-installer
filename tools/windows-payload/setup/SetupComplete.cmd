@echo off
rem Runs once, when Windows Setup has finished. Removes the setup files, which
rem hold a copy of Windows; the startup files beside them stay.
set LOG=C:\AuroraSetup\drivers.log
>> %LOG% echo [%DATE% %TIME%] Setup complete
if exist C:\AuroraSetup\drivers-after-setup pnputil /add-driver C:\AuroraSetup\drivers-after-setup\*.inf /subdirs /install >> %LOG% 2>&1
call C:\AuroraSetup\target.cmd
for %%l in (S T U V W Y Z) do if not exist %%l:\ set FREE=%%l:
mountvol %FREE% %AURORA_SETUP_VOLUME% >> %LOG% 2>&1
if exist %FREE%\aurora\target.cmd (
  rd /s /q %FREE%\sources %FREE%\boot >> %LOG% 2>&1
  rd /s /q %FREE%\aurora >> %LOG% 2>&1
)
mountvol %FREE% /D >> %LOG% 2>&1
exit /b 0

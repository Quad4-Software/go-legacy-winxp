@echo off
setlocal enableextensions enabledelayedexpansion

set SHARE=
set RESULT=
set OUT=
set EXITFILE=
set LOGFILE=
set STATUS=FAIL
set EXITCODE=1

echo go-legacy-winxp XP smoke starting > C:\OEM\started.txt

REM Wait for Samba share from dockur host.
for /L %%i in (1,1,60) do (
  if exist \\host.lan\Data\ (
    set SHARE=\\host.lan\Data
    goto share_ready
  )
  net use Z: \\host.lan\Data /persistent:no >nul 2>&1
  if exist Z:\ (
    set SHARE=Z:
    goto share_ready
  )
  ping -n 6 127.0.0.1 >nul
)

echo share unavailable > C:\OEM\share-error.txt
goto run_tests

:share_ready
set RESULT=%SHARE%\result.txt
set OUT=%SHARE%\smoke.out
set EXITFILE=%SHARE%\smoke.exit
set LOGFILE=%SHARE%\smoke.log
echo starting > "%RESULT%"

REM Launch the headless agent so scripts/xp-agent.sh can drive the guest.
if exist "%SHARE%\xp-agent.exe" (
  start "xp-agent" /min "%SHARE%\xp-agent.exe" "%SHARE%"
)

:run_tests
if exist C:\OEM\reticulum-go-winxp.exe (
  C:\OEM\reticulum-go-winxp.exe --version > C:\OEM\reticulum.out 2>&1
  set EXITCODE=!ERRORLEVEL!
  if !EXITCODE! neq 0 goto write_result
  findstr /C:"reticulum-go" C:\OEM\reticulum.out >nul
  if errorlevel 1 (
    echo reticulum-go version output missing marker > C:\OEM\smoke-386.out
    set EXITCODE=1
    goto write_result
  )
)

if not exist C:\OEM\xp-smoke-386.exe (
  echo missing C:\OEM\xp-smoke-386.exe > C:\OEM\smoke-386.out
  set EXITCODE=1
  goto write_result
)

C:\OEM\xp-smoke-386.exe > C:\OEM\smoke.tmp 2>&1
set EXITCODE=!ERRORLEVEL!
if exist C:\OEM\reticulum.out (
  echo reticulum-go --version ok > C:\OEM\smoke-386.out
  type C:\OEM\reticulum.out >> C:\OEM\smoke-386.out
) else (
  echo. > C:\OEM\smoke-386.out
)
type C:\OEM\smoke.tmp >> C:\OEM\smoke-386.out
if !EXITCODE! neq 0 goto write_result

set STATUS=PASS

:write_result
if not "!SHARE!"=="" (
  echo !STATUS! > "!RESULT!"
  echo !EXITCODE! > "!EXITFILE!"
  if exist C:\OEM\smoke-386.out copy /Y C:\OEM\smoke-386.out "!OUT!" >nul
  if not exist C:\OEM\smoke-386.out echo no smoke output captured > "!OUT!"
  if exist C:\OEM\reticulum.out copy /Y C:\OEM\reticulum.out "!SHARE!\reticulum.out" >nul
  echo status=!STATUS! > "!LOGFILE!"
  echo exit=!EXITCODE! >> "!LOGFILE!"
  echo --- stdout stderr --- >> "!LOGFILE!"
  if exist "!OUT!" type "!OUT!" >> "!LOGFILE!"
)

REM Boot-time retest hook for cached disks.
if not exist "%USERPROFILE%\Start Menu\Programs\Startup" mkdir "%USERPROFILE%\Start Menu\Programs\Startup"
echo @echo off > "%USERPROFILE%\Start Menu\Programs\Startup\go-xp-retest.bat"
echo if exist \\host.lan\Data\run.bat goto xp_retest_host >> "%USERPROFILE%\Start Menu\Programs\Startup\go-xp-retest.bat"
echo if exist Z:\run.bat goto xp_retest_z >> "%USERPROFILE%\Start Menu\Programs\Startup\go-xp-retest.bat"
echo goto xp_retest_done >> "%USERPROFILE%\Start Menu\Programs\Startup\go-xp-retest.bat"
echo :xp_retest_host >> "%USERPROFILE%\Start Menu\Programs\Startup\go-xp-retest.bat"
echo call \\host.lan\Data\run.bat >> "%USERPROFILE%\Start Menu\Programs\Startup\go-xp-retest.bat"
echo goto xp_retest_done >> "%USERPROFILE%\Start Menu\Programs\Startup\go-xp-retest.bat"
echo :xp_retest_z >> "%USERPROFILE%\Start Menu\Programs\Startup\go-xp-retest.bat"
echo call Z:\run.bat >> "%USERPROFILE%\Start Menu\Programs\Startup\go-xp-retest.bat"
echo :xp_retest_done >> "%USERPROFILE%\Start Menu\Programs\Startup\go-xp-retest.bat"

if not "!SHARE!"=="" (
  if "!STATUS!"=="PASS" shutdown -s -t 15
)

endlocal

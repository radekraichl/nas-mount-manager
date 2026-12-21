@echo off
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not "%~1"=="" goto run

rem Open at the top of the screen, tall enough for the logo and all menu items.
where wt.exe >nul 2>&1 || goto resize
start "" wt.exe -w new --pos 60,0 --size 110,46 "%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0mount manager.ps1" && exit /b 0

:resize
mode con cols=110 lines=46 >nul 2>&1

:run
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0mount manager.ps1" %*
exit /b %errorlevel%

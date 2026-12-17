@echo off
setlocal
cd /d "%~dp0"
if not "%~1"=="" (
    "%~dp0Console.bat" %*
)
where pwsh >nul 2>&1
if %errorlevel%==0 (
    pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0Dashboard.ps1" -Chrome
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Dashboard.ps1" -Chrome
)
if errorlevel 1 pause
endlocal

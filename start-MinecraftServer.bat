@echo off
setlocal
cd /d "%~dp0"
if not "%~1"=="" "%~dp0Console.bat" %*
title McLanServer RC9
echo.
echo    McLanServer  /  Choose a launcher
echo.
echo    [1] PowerShell console
echo    [2] Google Chrome
echo    [3] Desktop app - WebView2
echo    [Q] Quit
echo.
choice /C 123Q /N /M "Choose 1, 2, 3 or Q: "
if errorlevel 4 exit /b
if errorlevel 3 goto desktop
if errorlevel 2 goto browser
"%~dp0Console.bat"
exit /b
:browser
"%~dp0Chrome.bat"
exit /b
:desktop
start "" "%~dp0McLanServer.exe"

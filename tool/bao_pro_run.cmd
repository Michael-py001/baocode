@echo off
rem Runs the locally built BaoCode Pro beside the upstream BaoCode.
rem The compile-time BAOCODE_PRO default already isolates the data dir and
rem registry; these env vars are an explicit belt-and-braces for the guard.
set "BAOCODE_PRO=1"
if "%BAOCODE_DATA_DIR%"=="" set "BAOCODE_DATA_DIR=%APPDATA%\BaoCodePro"
start "" "%~dp0..\build\windows\x64\runner\Release\baocode.exe" %*

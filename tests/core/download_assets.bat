@echo off
setlocal
for %%i in ("%~dp0..\..") do set "ODIN_ROOT=%%~fi"
"%ODIN_ROOT%\odin.exe" run "%ODIN_ROOT%\misc\fixture-downloader" -o:speed -vet -vet-tabs -strict-style -vet-style -warnings-as-errors -disallow-do "-out:%TEMP%\fixture-downloader.exe" -- tests %*
exit /b %errorlevel%

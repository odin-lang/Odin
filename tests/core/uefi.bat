@echo off
setlocal EnableDelayedExpansion
pushd "%~dp0..\.."
set "ROOT=%CD%"

if not defined QEMU_DIR set "QEMU_DIR=C:\Program Files\qemu"
if not defined OVMF_CODE set "OVMF_CODE=%QEMU_DIR%\share\edk2-x86_64-code.fd"
if not defined OVMF_VARS set "OVMF_VARS=%QEMU_DIR%\share\edk2-i386-vars.fd"
if not defined MKFAT set "MKFAT=mkfat"
if not defined UEFI_TIMEOUT set UEFI_TIMEOUT=300
if not defined UEFI_QEMU_ACCEL set "UEFI_QEMU_ACCEL=-accel whpx -accel tcg"

set "FLAGS=-build-mode:test -target:uefi_amd64 -vet -vet-tabs -strict-style -vet-style -warnings-as-errors -disallow-do -define:ODIN_TEST_FANCY=false -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"

set NORMAL_PACKAGES=sys/info archive/sevenz archive/tar archive/zip bytes container crypto/bigint crypto/x509 diff encoding/asn1 encoding/base32 encoding/base64 encoding/cbor encoding/csv encoding/endian encoding/entity encoding/hex encoding/hxa encoding/ini encoding/json encoding/json/differential encoding/json/user_unmarshaler encoding/pem encoding/uuid encoding/varint encoding/xml flags fmt hash io math/big math/big_cutoffs math/bits math/fixed math/linalg/hlsl math/noise mem odin os path/filepath reflect runtime simd sort strconv strings sys/uefi terminal/ansi text/edit text/i18n text/match text/regex text/scanner time unicode
set SPEED_PACKAGES=compress crypto crypto/noise crypto/wycheproof crypto/x509_limbo slice
set SKIP_PACKAGES=
if "%~1"=="" if "%UEFI_QEMU_ACCEL:whpx=%"=="%UEFI_QEMU_ACCEL%" set SKIP_PACKAGES=archive/sevenz archive/zip compress crypto crypto/wycheproof diff encoding/json/differential math/big slice

set "OUT=%TEMP%\odin-uefi-tests"
if exist "%OUT%" rmdir /s /q "%OUT%"
mkdir "%OUT%" || goto :error
set "ROOT_DRIVE=%ROOT:~0,1%"
set "ROOT_PATH=%ROOT:~3%"
(
	echo @echo -off
	echo map %ROOT_DRIVE% fs1:
	echo set TZDIR %ROOT_DRIVE%:\%ROOT_PATH%\tests\core\assets\TZif
	echo fs1:
	echo echo ODIN_TEST_START
	echo fs0:\test.efi
	echo echo ODIN_TEST_END %%lasterror%%
	echo reset -s
) > "%OUT%\startup.nsh"
set "IMG_ROOT=%ROOT_PATH:\=/%"
"%MKFAT%" "%OUT%\assets.img" -size:1G -label:ODINASSETS "%ROOT%\base=%IMG_ROOT%/base" "%ROOT%\core=%IMG_ROOT%/core" "%ROOT%\vendor=%IMG_ROOT%/vendor" "%ROOT%\examples=%IMG_ROOT%/examples" "%ROOT%\tests\core=%IMG_ROOT%/tests/core" >nul || goto :error

set FAILED=
if not "%~1"=="" (
	for %%p in (%*) do (
		echo  %SPEED_PACKAGES% | findstr /c:" %%p " >nul && call :run_package %%p -o:speed || call :run_package %%p ""
	)
) else (
	for %%p in (%NORMAL_PACKAGES%) do call :run_package %%p ""
	for %%p in (%SPEED_PACKAGES%) do call :run_package %%p -o:speed
)

popd
if defined FAILED (
	echo Failed:%FAILED%
	exit /b 1
)
exit /b 0

:error
popd
exit /b 1

:run_package
set "PKG=%~1"
echo tests/core/%PKG%
echo  %SKIP_PACKAGES% | findstr /c:" %PKG% " >nul && (
	echo   SKIP ^(no hardware acceleration^)
	exit /b 0
)
del /q "%OUT%\test.efi" "%OUT%\test.img" "%OUT%\test.log" "%OUT%\qemu.pid" "%OUT%\qemu.log" 2>nul
copy /y "%OVMF_VARS%" "%OUT%\vars.fd" >nul
"%ROOT%\odin.exe" build "tests/core/%PKG%" %FLAGS% %~2 -out:"%OUT%\test.efi" || (
	echo   BUILD FAILED
	set "FAILED=!FAILED! %PKG%"
	exit /b 0
)
set "SHELL_ARG="
if defined UEFI_SHELL set "SHELL_ARG="%UEFI_SHELL%=EFI/BOOT/BOOTX64.EFI""
"%MKFAT%" "%OUT%\test.img" -size:64M -label:ODINTEST "%OUT%\test.efi=test.efi" "%OUT%\startup.nsh=startup.nsh" %SHELL_ARG% >nul || (
	echo   mkfat failed
	set "FAILED=!FAILED! %PKG%"
	exit /b 0
)
start "" /b "%QEMU_DIR%\qemu-system-x86_64.exe" -machine q35 -m 2048 %UEFI_QEMU_ACCEL% -display none -monitor none -serial "file:%OUT%\test.log" -no-reboot -net none -d cpu_reset,guest_errors -D "%OUT%\qemu.log" -device virtio-rng-pci -drive "if=pflash,format=raw,readonly=on,file=%OVMF_CODE%" -drive "if=pflash,format=raw,file=%OUT%\vars.fd" -drive "if=virtio,format=raw,file=%OUT%\test.img" -drive "if=virtio,format=raw,file=%OUT%\assets.img" -pidfile "%OUT%\qemu.pid" %UEFI_QEMU_FLAGS%

set QPID=
set RESULT=TIMEOUT
for /l %%s in (1,1,%UEFI_TIMEOUT%) do if "!RESULT!"=="TIMEOUT" (
	ping -n 2 127.0.0.1 >nul
	if not defined QPID if exist "%OUT%\qemu.pid" set /p QPID=<"%OUT%\qemu.pid"
	findstr /c:"ODIN_TEST_RESULT" "%OUT%\test.log" >nul 2>&1 && set RESULT=DONE
	findstr /c:"X64 Exception Type" "%OUT%\test.log" >nul 2>&1 && set RESULT=CRASH
	if defined QPID (
		tasklist /fi "PID eq !QPID!" /nh | find "!QPID!" >nul || if "!RESULT!"=="TIMEOUT" set RESULT=EXITED
	)
)
if defined QPID (
	if "%RESULT%"=="DONE" ping -n 3 127.0.0.1 >nul
	tasklist /fi "PID eq !QPID!" /nh | find "!QPID!" >nul && taskkill /f /pid !QPID! >nul
)

if "%RESULT%"=="EXITED" findstr /c:"ODIN_TEST_RESULT" "%OUT%\test.log" >nul 2>&1 && set RESULT=DONE
findstr /c:"ODIN_TEST_RESULT" "%OUT%\test.log" 2>nul
if "%RESULT%"=="DONE" (
	findstr /c:"ODIN_TEST_RESULT" "%OUT%\test.log" | findstr /c:" fail=0" >nul && (
		if "%PKG%"=="sys/info" type "%OUT%\test.log"
		exit /b 0
	)
	set RESULT=FAIL
)
echo   %RESULT%
type "%OUT%\test.log"
echo.
if exist "%OUT%\qemu.log" for %%f in ("%OUT%\qemu.log") do if %%~zf gtr 0 (
	echo QEMU log:
	type "%OUT%\qemu.log"
)
set "FAILED=!FAILED! %PKG%"
exit /b 0

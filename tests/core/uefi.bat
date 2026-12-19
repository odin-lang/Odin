@echo off
setlocal EnableDelayedExpansion
if "%~1"==":job" goto :job
pushd "%~dp0..\.."
set "ROOT=%CD%"
set "SELF=%~f0"

if not defined QEMU_DIR set "QEMU_DIR=C:\Program Files\qemu"
if not defined OVMF_CODE set "OVMF_CODE=%QEMU_DIR%\share\edk2-x86_64-code.fd"
if not defined OVMF_VARS set "OVMF_VARS=%QEMU_DIR%\share\edk2-i386-vars.fd"
if not defined MKFAT set "MKFAT=mkfat"
if not defined UEFI_TIMEOUT set UEFI_TIMEOUT=300
if not defined UEFI_JOBS set UEFI_JOBS=4
if not defined UEFI_QEMU_ACCEL set "UEFI_QEMU_ACCEL=-accel whpx -accel tcg"

set "FLAGS=-build-mode:test -target:uefi_amd64 -o:speed -vet -vet-tabs -strict-style -vet-style -warnings-as-errors -disallow-do -define:ODIN_TEST_FANCY=false -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"

set PACKAGES=sys/info compress archive/zip archive/sevenz slice math/big encoding/json/differential crypto/wycheproof diff odin crypto archive/tar bytes container crypto/bigint crypto/noise crypto/x509 crypto/x509_limbo encoding/asn1 encoding/base32 encoding/base64 encoding/cbor encoding/csv encoding/endian encoding/entity encoding/hex encoding/hxa encoding/ini encoding/json encoding/json/user_unmarshaler encoding/pem encoding/uuid encoding/varint encoding/xml flags fmt hash io math/big_cutoffs math/bits math/fixed math/linalg/hlsl math/noise mem os path/filepath reflect runtime simd sort strconv strings sys/uefi terminal/ansi text/edit text/i18n text/match text/regex text/scanner time unicode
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

if not "%~1"=="" set "PACKAGES=%*"
for %%p in (%PACKAGES%) do (
	call :wait_for_jobs %UEFI_JOBS%
	call :start_job %%p
)
call :wait_for_jobs 1

popd
set FAILED=
for /d %%d in ("%OUT%\*") do if exist "%%d\failed" for /f "usebackq delims=" %%f in ("%%d\failed") do set "FAILED=!FAILED! %%f"
if defined FAILED (
	echo Failed:%FAILED%
	exit /b 1
)
exit /b 0

:error
popd
exit /b 1

:wait_for_jobs
set RUNNING=0
for /d %%d in ("%OUT%\*") do if not exist "%%d\done" set /a RUNNING+=1
if !RUNNING! geq %~1 (
	ping -n 2 127.0.0.1 >nul
	goto :wait_for_jobs
)
exit /b 0

:start_job
set "PKG=%~1"
set "DIR=%OUT%\!PKG:/=_!"
mkdir "%DIR%"
start "" /b cmd /c ""%SELF%" :job %PKG% "%DIR%""
exit /b 0

:job
set "PKG=%~2"
set "DIR=%~3"
call :run_package > "%DIR%\report" 2>&1 || echo %PKG%> "%DIR%\failed"
type "%DIR%\report"
type nul > "%DIR%\done"
exit /b 0

:run_package
echo tests/core/%PKG%
echo  %SKIP_PACKAGES% | findstr /c:" %PKG% " >nul && (
	echo   SKIP ^(no hardware acceleration^)
	exit /b 0
)
copy /y "%OVMF_VARS%" "%DIR%\vars.fd" >nul
set "SLIM="
findstr /m /c:"ODIN_TEST_SLIM" "%ROOT%\tests\core\%PKG:/=\%\*.odin" >nul 2>&1 && set "SLIM=-define:ODIN_TEST_SLIM=true"
"%ROOT%\odin.exe" build "tests/core/%PKG%" %FLAGS% %SLIM% -out:"%DIR%\test.efi" || (
	echo   BUILD FAILED
	exit /b 1
)
set "SHELL_ARG="
if defined UEFI_SHELL set "SHELL_ARG="%UEFI_SHELL%=EFI/BOOT/BOOTX64.EFI""
"%MKFAT%" "%DIR%\test.img" -size:64M -label:ODINTEST "%DIR%\test.efi=test.efi" "%OUT%\startup.nsh=startup.nsh" %SHELL_ARG% >nul || (
	echo   mkfat failed
	exit /b 1
)
start "" /b "%QEMU_DIR%\qemu-system-x86_64.exe" -machine q35 -m 2048 %UEFI_QEMU_ACCEL% -display none -monitor none -serial "file:%DIR%\test.log" -no-reboot -net none -d cpu_reset,guest_errors -D "%DIR%\qemu.log" -device virtio-rng-pci -drive "if=pflash,format=raw,readonly=on,file=%OVMF_CODE%" -drive "if=pflash,format=raw,file=%DIR%\vars.fd" -drive "if=virtio,format=raw,file=%DIR%\test.img" -drive "if=virtio,format=raw,snapshot=on,file=%OUT%\assets.img" -pidfile "%DIR%\qemu.pid" %UEFI_QEMU_FLAGS%

set QPID=
set RESULT=TIMEOUT
for /l %%s in (1,1,%UEFI_TIMEOUT%) do if "!RESULT!"=="TIMEOUT" (
	ping -n 2 127.0.0.1 >nul
	if not defined QPID if exist "%DIR%\qemu.pid" set /p QPID=<"%DIR%\qemu.pid"
	findstr /c:"ODIN_TEST_RESULT" "%DIR%\test.log" >nul 2>&1 && set RESULT=DONE
	findstr /c:"X64 Exception Type" "%DIR%\test.log" >nul 2>&1 && set RESULT=CRASH
	if defined QPID (
		tasklist /fi "PID eq !QPID!" /nh | find "!QPID!" >nul || if "!RESULT!"=="TIMEOUT" set RESULT=EXITED
	)
)
if defined QPID (
	if "%RESULT%"=="DONE" ping -n 3 127.0.0.1 >nul
	tasklist /fi "PID eq !QPID!" /nh | find "!QPID!" >nul && taskkill /f /pid !QPID! >nul
)

if "%RESULT%"=="EXITED" findstr /c:"ODIN_TEST_RESULT" "%DIR%\test.log" >nul 2>&1 && set RESULT=DONE
findstr /c:"ODIN_TEST_RESULT" "%DIR%\test.log" 2>nul
if "%RESULT%"=="DONE" (
	findstr /c:"ODIN_TEST_RESULT" "%DIR%\test.log" | findstr /c:" fail=0" >nul && (
		if "%PKG%"=="sys/info" (
			type "%DIR%\test.log"
			echo.
		)
		exit /b 0
	)
	set RESULT=FAIL
)
echo   %RESULT%
type "%DIR%\test.log"
echo.
if exist "%DIR%\qemu.log" for %%f in ("%DIR%\qemu.log") do if %%~zf gtr 0 (
	echo QEMU log:
	type "%DIR%\qemu.log"
)
exit /b 1

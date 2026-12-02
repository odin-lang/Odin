@echo off
rem Builds lib\android\<abi>\stb_*.a for every Android ABI with the NDK's clang.
rem Needs ODIN_ANDROID_NDK to point at an NDK.
setlocal

if "%ODIN_ANDROID_NDK%"=="" (
    echo ODIN_ANDROID_NDK is not set
    exit /b 1
)

rem Odin's minimum Android API level.
set API=29
set BIN=%ODIN_ANDROID_NDK%\toolchains\llvm\prebuilt\windows-x86_64\bin

pushd "%~dp0" || exit /b 1

for %%P in (arm64-v8a:aarch64-linux-android x86_64:x86_64-linux-android armeabi-v7a:armv7a-linux-androideabi x86:i686-linux-android) do (
    for /f "tokens=1,2 delims=:" %%A in ("%%P") do (
        if not exist "..\lib\android\%%A" mkdir "..\lib\android\%%A"
        for %%N in (stb_image stb_image_write stb_image_resize2 stb_truetype stb_rect_pack stb_vorbis stb_sprintf) do (
            "%BIN%\clang.exe" --target=%%B%API% -c -O2 -fPIC %%N.c -o %%N_%%A.o
            if errorlevel 1 (
                popd
                exit /b 1
            )
            if exist "..\lib\android\%%A\%%N.a" del "..\lib\android\%%A\%%N.a"
            "%BIN%\llvm-ar.exe" rcs "..\lib\android\%%A\%%N.a" %%N_%%A.o
            if errorlevel 1 (
                popd
                exit /b 1
            )
            del %%N_%%A.o
        )
    )
)

popd

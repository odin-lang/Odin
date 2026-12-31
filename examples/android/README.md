# Android

A NativeActivity app in Odin. It starts at `main` through `core:sys/android/native_app_glue`, fills its window with a colour that follows a touch, and reads `app/assets/hello.txt` through `core:os`.

## Requirements

- The Android SDK with build-tools, a platform, and the NDK.
  - Install them with `sdkmanager "build-tools;37.0.0" "platforms;android-36" "ndk;30.0.16248370"`. Packages unzipped by hand work too, whatever their folder names. Odin's bindings come from NDK r30.
  - The SDK is found through `ODIN_ANDROID_SDK`, `ANDROID_HOME`, or `ANDROID_SDK_ROOT`, else where Android Studio installs it: `%LocalAppData%\Android\Sdk`, `~/Library/Android/sdk`, or `~/Android/Sdk`.
  - The NDK is `ODIN_ANDROID_NDK`, else the newest in the SDK's `ndk/` folder.
  - The bundler uses the newest build-tools and platform. The newest platform's API level is the app's target SDK.
- A JDK, through `JAVA_HOME` or `PATH`.
- A signing key. By default this is the debug keystore that Android Studio makes, `~/.android/debug.keystore`. Otherwise pass `-android-keystore`, `-android-keystore-alias`, and `-android-keystore-password`.
- For an `.aab`, bundletool's `.jar`, as `ODIN_ANDROID_BUNDLETOOL`.

## Layout

| Path                      | What                                                                       |
|---------------------------|----------------------------------------------------------------------------|
| `main.odin`               | The app.                                                                   |
| `app/AndroidManifest.xml` | Names the activity, `org.odin_lang.OdinActivity`, and the library to load. |
| `app/res/`                | Resources: here only the app's name.                                       |
| `app/assets/`             | Files the app reads under `/android_asset` with `core:os`.                 |
| `app/lib/<abi>/`          | `libexample.so` for each ABI, built by the bundler.                        |

## Building

Build the package for each ABI and bundle the `app` directory in one step:

```sh
odin bundle android examples/android -android-app:examples/android/app -minimum-os-version:29 -out:examples/android/example.apk
```

- The bundler runs `odin build examples/android -target:<target> -subtarget:android -build-mode:shared` for each ABI. The library's name, `example`, comes from the manifest's `android.app.lib_name`.
- `-android-abis` picks the ABIs: `arm64-v8a` (`linux_arm64`), `armeabi-v7a` (`linux_arm32`), `x86` (`linux_i386`), and `x86_64` (`linux_amd64`). The default, `arm64-v8a,x86_64`, covers phones and the emulator.
- Build flags such as `-o:speed`, `-debug`, or `-define` are passed on to each build, as is `-minimum-os-version`. It defaults to 34, and 29 is the lowest Odin supports.
- `-out:examples/android/example.aab` makes an Android App Bundle for Google Play instead.

The libraries can also be built by hand, one per ABI, and the `app` directory bundled as it is:

```sh
mkdir -p examples/android/app/lib/arm64-v8a
odin build examples/android -target:linux_arm64 -subtarget:android -minimum-os-version:29 -build-mode:shared -out:examples/android/app/lib/arm64-v8a/libexample.so
odin bundle android examples/android/app -minimum-os-version:29 -out:examples/android/example.apk
```

## Running

```sh
adb install examples/android/example.apk
adb shell am start -n org.odin_lang.example/org.odin_lang.OdinActivity
adb logcat -s OdinExample org.odin_lang.example
```

`core:log`'s console logger writes to logcat with its `ident` as the tag. stdout and stderr go to logcat too, tagged with the package name. Back ends `main`, and the process with it.

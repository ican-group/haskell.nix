# Confluence for Android

A tap-only puzzle about wave fronts meeting. The game is Haskell, built by
haskell.nix. This directory holds a minimal Kotlin app that shows it. CI
does not build the app, because that needs the Android SDK.

## What is in the zip

| path | what |
|---|---|
| `jniLibs/<abi>/libconfluence.so` | The game as a JNI library. It holds the GHC runtime, `base` and the `confluence` library, linked statically. It needs only `libc`, `libdl`, `libm`, `liblog` and `libjnigraphics` from the device. |
| `bin/confluence-selftest` | A static exe that replays the built-in solutions and prints checksums. It prints the platform facts to stderr. |
| `bin/confluence` | The terminal version of the game, as a static exe. It takes mouse input. |
| `host/` | This Kotlin app: `settings.gradle.kts`, `build.gradle.kts` and `app/`. |

`<abi>` is `arm64-v8a` (aarch64) or `armeabi-v7a` (armv7a). Each zip has
one ABI.

## Building the app

1. Put each ABI's library where Gradle packages native libraries:

   ```
   host/app/src/main/jniLibs/arm64-v8a/libconfluence.so
   host/app/src/main/jniLibs/armeabi-v7a/libconfluence.so
   ```

   You can copy the zip's `jniLibs` directory to `host/app/src/main/`.
2. Open `host/` in Android Studio. You can also run `gradle :app:assembleDebug`
   with Gradle 8.9 or newer and `ANDROID_HOME` set.
3. Install the APK with `adb install app/build/outputs/apk/debug/app-debug.apk`.

`minSdk` is 35 because CI links the library against the API 35 NDK
libraries. Before you lower it, check that every undefined symbol in
`readelf --dyn-syms -W libconfluence.so` exists in the older `libc`.

## How it fits together

- `Native.kt` loads `libconfluence.so`. That runs its `JNI_OnLoad`
  (`platform/android/jni/onload.c`), which calls `hs_init`.
- `Native.new`, `tap`, `tick` and `render` are Haskell
  `foreign export ccall "Java_org_haskell_confluence_Native_<name>"`
  functions, in `platform/android/jni/Exports.hs`. There is no C glue
  between them and the JVM.
- `render` locks the `Bitmap`'s pixels with `AndroidBitmap_lockPixels`
  (`libjnigraphics`). The shared renderer then writes RGBA bytes straight
  into them.
- `MainActivity.kt` draws that 360x520 bitmap scaled to fit the screen. It
  maps each touch back to bitmap pixels for `Native.tap`. While an
  animation runs, it calls `Native.tick` every 120 ms from a
  `Choreographer` frame callback.
- `Native.new` writes the platform facts to logcat under the tag
  `confluence`. These come from `__system_property_get` (model and Android
  version), `clock_gettime` and `getrandom`. To see them, run
  `adb logcat -s confluence`.

## Running the exes

```
adb push bin/confluence-selftest bin/confluence /data/local/tmp/
adb shell /data/local/tmp/confluence-selftest
adb shell -t /data/local/tmp/confluence    # needs a terminal with mouse support
```

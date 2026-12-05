# Confluence

A small, original tap-only puzzle. haskell.nix builds it for every target CI
has, plus iOS: Linux (glibc and static musl), macOS, Windows, the GHC
JavaScript backend, wasm and Android. It depends only on `base`; wasm also uses
`ghc-experimental`.

## The game

- **The board:** a 9x9 board holds stones and seeds.
- **Placing drops:** tap empty cells to place drops. Tap a drop again to give it
  a delay (0-3), and a fourth time to remove it.
- **Release:** waves spread from each drop, one cell per tick, starting at the
  drop's delay. They flow around stones, along shortest paths.
- **Blooms:** a seed blooms when two or more wave fronts reach it on the same
  tick. Bloom every seed to finish the level.
- **Feedback:** orange marks show where fronts met on an empty cell, so you can
  read the geometry and try again.
- **Level generation:** levels come from the level number. The generator hides
  a solution and places the seeds where that solution's fronts meet, so every
  level can be solved.

## How the code is split

| directory | what is there |
|---|---|
| `src/Confluence/` | The shared, pure core: game, level generator, scene, software renderer (360x520 RGBA/BGRA with a built-in font), ANSI renderer and self-test. |
| `platform/<p>/Platform.hs` | Facts from low-level platform APIs: `uname`/`sysinfo`/`getrandom` (Linux), `sysctlbyname`/`mach_absolute_time` (macOS, iOS), `GetNativeSystemInfo`/`RtlGetVersion`/`BCryptGenRandom` (Windows), `__system_property_get` (Android), browser APIs via the JS FFI (ghcjs), WASI via wasi-libc (wasm). |
| `frontend/<p>/Main.hs` | The interactive app: a terminal UI with mouse support (posix, including Android `adb shell`), a GDI window (Windows), a canvas page (ghcjs, wasm reactor with JSFFI). |
| `platform/android/jni/` | JNI entry points for `libconfluence.so`, drawing into an `android.graphics.Bitmap` through `AndroidBitmap_lockPixels`. |
| `platform/ios/Exports.hs`, `include/confluence.h` | The C ABI of the iOS static library. |
| `hosts/android/`, `hosts/ios/` | Minimal Kotlin and SwiftUI host apps. These are not built in CI; each has its own README. |
| `web/` | The pages, a WASI shim, and `harness.mjs`, a headless node test of the browser code. |
| `nix/*.nix` | The CI jobs for each target. |

`confluence.cabal` selects the platform code with `hs-source-dirs` under
`arch(javascript)`, `arch(wasm32)`, `os(windows)`, `os(osx)` and two manual
flags:
- `ios`: with the native darwin GHC, cabal always sees `os(osx)`.
- `android`: haskell.nix's Android GHCs report the target OS as `linux`.

`default.nix` turns the flags on.

## The cross-target check

`confluence-selftest` replays the built-in solutions for levels 1-3 and prints
an FNV-1a checksum of every rendered frame. Its output must match
`expected-selftest.txt` byte for byte on every target. The same comparison is
also made by:
- the node harness, which replays the taps through the ghcjs and wasm browser
  frontends;
- the iOS C driver, which uses the static library;
- the Windows `--gdi-selftest`, which renders through a GDI memory DC.

## Artifacts

Each zip is listed in `nix-support/hydra-build-products`, so it can be
downloaded from Hydra:

| target | job | contents |
|---|---|---|
| Linux, macOS | `posix-zip` | the terminal `confluence` exe (static on musl) |
| Windows | `dist` | `confluence.exe` (GDI window) and any DLLs it needs |
| ghcjs, wasm | `web-bundle` | `index.html` and `all.js` (minified with Closure Compiler) or `confluence.wasm` and its glue; serve the directory and open the page |
| Android | `dist` | `jniLibs/<abi>/libconfluence.so`, the static exes and the Kotlin host |
| iOS (aarch64-darwin) | `ios-library` | `libconfluence.a` and its archives converted to the iOS platform with `mac2ios`, `confluence.h` and the Swift host |

Every executable and library in these zips is stripped.

## Sizes

These are the sizes of what each target ships, for every compiler CI builds
it with. The `*-sizes` jobs measure them, and `update-sizes.sh` (on a
machine that can build for Linux and macOS) rewrites the tables below from
those jobs. Do not edit them by hand. The README is not part of the test's
source, so updating it rebuilds nothing.

- **Web:** the gzipped figure is what a browser downloads.
- **Windows:** the row includes the libgmp and libffi DLLs when a compiler
  needs them.
- **iOS:** the row is the static library linked into the CI's C driver and
  stripped, which is about what an App Store build of the app adds.

<!-- sizes:begin -->
Compressed with gzip -6 (what a web server typically sends, and
close to the zips Hydra offers):

| Platform | Artifact | ghc967 | ghc984 | ghc9103 | ghc9124 | ghc9142 | ghc9142llvm | ghc914-sh |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| Web, GHC JavaScript backend | `all.js` (Closure Compiler ADVANCED) | – | 179 KB | – | 180 KB | 174 KB | – | 185 KB |
| Web, GHC JavaScript backend | the whole page | – | 180 KB | – | 181 KB | 175 KB | – | 186 KB |
| Web, wasm | `confluence.wasm` | – | – | – | 444 KB | 451 KB | – | 476 KB |
| Web, wasm | the whole page | – | – | – | 449 KB | 456 KB | – | 481 KB |
| Linux glibc aarch64 | `confluence` (terminal UI) | 1.41 MB | 1.40 MB | 1.42 MB | 1.41 MB | 1.60 MB | 2.06 MB | 1.54 MB |
| Linux glibc x86_64 | `confluence` (terminal UI) | 1.35 MB | 1.33 MB | 1.36 MB | 1.36 MB | 1.53 MB | 2.09 MB | 1.43 MB |
| Linux musl aarch64 (static) | `confluence` (terminal UI) | 1.81 MB | 1.79 MB | 1.82 MB | 1.81 MB | 2.00 MB | 2.46 MB | 1.77 MB |
| Linux musl i686 (static) | `confluence` (terminal UI) | 1.94 MB | 1.93 MB | 1.93 MB | 1.93 MB | 2.13 MB | – | 1.65 MB |
| Linux musl x86_64 (static) | `confluence` (terminal UI) | 1.75 MB | 1.72 MB | 1.75 MB | 1.75 MB | 1.91 MB | 2.41 MB | 1.66 MB |
| macOS arm64 | `confluence` (terminal UI) | 1.75 MB | 1.72 MB | 1.77 MB | 1.77 MB | 1.99 MB | 2.50 MB | 1.97 MB |
| Windows x86_64 (msvcrt) | `confluence.exe` (GDI window) and the DLLs it needs | 1.90 MB | 1.88 MB | 1.90 MB | 1.90 MB | 2.08 MB | – | 1.65 MB |
| Windows x86_64 (ucrt) | `confluence.exe` (GDI window) and the DLLs it needs | 1.88 MB | 1.85 MB | 1.88 MB | 1.88 MB | 2.06 MB | – | 1.65 MB |
| Android arm64-v8a | `libconfluence.so` (JNI library for the app) | – | – | – | 2.53 MB | 2.74 MB | 3.18 MB | 2.56 MB |
| Android arm64-v8a | `confluence` (static terminal exe, for `adb shell`) | – | – | – | 2.42 MB | 2.61 MB | 3.05 MB | 2.42 MB |
| Android armeabi-v7a | `libconfluence.so` (JNI library for the app) | – | – | – | 3.00 MB | 3.30 MB | 3.30 MB | 3.03 MB |
| Android armeabi-v7a | `confluence` (static terminal exe, for `adb shell`) | – | – | – | 2.97 MB | 3.25 MB | 3.25 MB | 2.98 MB |
| iOS arm64 | `libconfluence.a` linked into an executable (the C driver) | 1.94 MB | 1.91 MB | 1.95 MB | 1.95 MB | 2.18 MB | 2.68 MB | 2.01 MB |

Uncompressed:

| Platform | Artifact | ghc967 | ghc984 | ghc9103 | ghc9124 | ghc9142 | ghc9142llvm | ghc914-sh |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| Web, GHC JavaScript backend | `all.js` (Closure Compiler ADVANCED) | – | 842 KB | – | 806 KB | 787 KB | – | 820 KB |
| Web, GHC JavaScript backend | the whole page | – | 844 KB | – | 807 KB | 788 KB | – | 821 KB |
| Web, wasm | `confluence.wasm` | – | – | – | 1.63 MB | 1.67 MB | – | 1.81 MB |
| Web, wasm | the whole page | – | – | – | 1.65 MB | 1.68 MB | – | 1.83 MB |
| Linux glibc aarch64 | `confluence` (terminal UI) | 7.49 MB | 7.35 MB | 7.46 MB | 6.27 MB | 7.06 MB | 8.57 MB | 6.92 MB |
| Linux glibc x86_64 | `confluence` (terminal UI) | 6.94 MB | 6.77 MB | 6.95 MB | 5.82 MB | 6.55 MB | 8.36 MB | 6.62 MB |
| Linux musl aarch64 (static) | `confluence` (terminal UI) | 8.21 MB | 8.00 MB | 8.11 MB | 6.92 MB | 7.71 MB | 9.22 MB | 7.25 MB |
| Linux musl i686 (static) | `confluence` (terminal UI) | 7.04 MB | 6.89 MB | 6.91 MB | 5.77 MB | 6.48 MB | – | 5.08 MB |
| Linux musl x86_64 (static) | `confluence` (terminal UI) | 7.95 MB | 7.77 MB | 7.94 MB | 6.80 MB | 7.58 MB | 9.25 MB | 6.93 MB |
| macOS arm64 | `confluence` (terminal UI) | 8.44 MB | 8.23 MB | 8.38 MB | 7.22 MB | 8.12 MB | 9.90 MB | 7.94 MB |
| Windows x86_64 (msvcrt) | `confluence.exe` (GDI window) and the DLLs it needs | 9.10 MB | 8.90 MB | 9.06 MB | 7.93 MB | 8.71 MB | – | 7.24 MB |
| Windows x86_64 (ucrt) | `confluence.exe` (GDI window) and the DLLs it needs | 9.05 MB | 8.85 MB | 9.02 MB | 7.89 MB | 8.67 MB | – | 7.24 MB |
| Android arm64-v8a | `libconfluence.so` (JNI library for the app) | – | – | – | 10.65 MB | 11.61 MB | 13.10 MB | 11.00 MB |
| Android arm64-v8a | `confluence` (static terminal exe, for `adb shell`) | – | – | – | 7.96 MB | 8.77 MB | 10.26 MB | 8.17 MB |
| Android armeabi-v7a | `libconfluence.so` (JNI library for the app) | – | – | – | 9.21 MB | 10.23 MB | 10.23 MB | 9.66 MB |
| Android armeabi-v7a | `confluence` (static terminal exe, for `adb shell`) | – | – | – | 8.37 MB | 9.33 MB | 9.33 MB | 8.76 MB |
| iOS arm64 | `libconfluence.a` linked into an executable (the C driver) | 8.80 MB | 8.60 MB | 8.71 MB | 7.55 MB | 8.49 MB | 10.25 MB | 8.04 MB |
<!-- sizes:end -->

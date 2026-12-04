# Confluence on iOS

`confluence-ios.zip` (the `ios-library` job) holds:

| path | what |
|---|---|
| `lib/libconfluence.a` | the game, its Haskell dependencies and the GHC runtime (`ghc -staticlib`) |
| `lib/libffi.a`, `lib/libgmp.a` | C libraries the runtime needs (only those the compiler uses) |
| `link-flags` | further linker flags an app needs, e.g. `-liconv` and `-Wl,-u,...` |
| `include/confluence.h` | the C interface |
| `host/` | these sources: a SwiftUI app, a bridging header and the CI driver |

The archives were built by the native aarch64-darwin GHC for macOS, then each
object's `LC_BUILD_VERSION` platform was rewritten to iOS (2) with `mac2ios`
from zw3rk/mobile-core-tools.  They are for **devices** (arm64) only.  For the
simulator on an Apple-silicon Mac, retag copies of the macOS archives with
`mac2ios -s` (platform 7) instead.

## Xcode

1. File > New > Project > iOS > App.  Interface: SwiftUI, language: Swift.
2. Delete the generated `ContentView.swift` and `<Name>App.swift`, and add
   `host/ConfluenceApp.swift`, `host/ConfluenceView.swift` and
   `host/Confluence-Bridging-Header.h` to the target.  (`host/driver.c` is
   the CI test; leave it out.)
3. Add the three archives in `lib/` under the target's General > Frameworks,
   Libraries, and Embedded Content.
4. Build Settings of the target:
   - Objective-C Bridging Header: `$(PROJECT_DIR)/host/Confluence-Bridging-Header.h`
     (adjust to where you put it);
   - Header Search Paths: the unzipped `include` directory;
   - Library Search Paths: the unzipped `lib` directory;
   - Other Linker Flags: the contents of `link-flags`;
   - Supported Destinations: iPhone (and iPad) only, no simulator (see above).
5. Run on a device.  Tap cells to place drops, tap a drop again to change
   its delay, then tap Release.

The app calls `confluence_init()` once (it starts the GHC runtime with
`hs_init`), then `confluence_new(1)`.  Each touch becomes
`confluence_tap(x, y)` in the 360x520 logical screen, and while
`confluence_animating()` a `CADisplayLink` calls `confluence_tick()` every
`confluence_tick_millis()` ms until it returns 0.  The frame is drawn by
`confluence_render` into an RGBA buffer that the view turns into a `CGImage`.
The platform facts (`hw.machine`, `kern.osproductversion`, Mach uptime) are
printed to the Xcode console.

## Limitations

- Compilers: the hadrian-built aarch64-darwin GHCs compile their C code (RTS,
  `base`'s cbits) for `apple-a7`.  Two kinds do not, so their apps need an
  A12 (iPhone XS) or newer, and the CI job only counts the newer
  instructions: `ghc914-sh`, whose RTS may use ARMv8.1 atomics, and the
  `llvm` GHCs, whose LLVM backend targets ARMv8.3 with atomics (GHC's
  `llvm-targets`) for all Haskell code, their own libraries included.
  Every haskell.nix aarch64-darwin GHC is built without the RTS's large
  address space (a 1 TB reservation that iOS refuses); `confluence_init`
  passes `-xr1g` in case the RTS has it anyway.
- Only one game per process: the handle is global.

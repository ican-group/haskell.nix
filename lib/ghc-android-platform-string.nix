# The `target platform string` an Android GHC should report, i.e. what
# `ghc --info` gives as `Target platform`: `arm-unknown-linux-android` /
# `aarch64-unknown-linux-android`, as GHC <= 9.8 did.
#
# GHC >= 9.10 (hadrian) and ghc914-sh (`ghc-toolchain --output-settings`)
# write ghc-toolchain's triple there instead, and ghc-toolchain has no Android
# OS (GHC's `ArchOS` maps it to `OSLinux`) and spells 32-bit ARM `armv7`, so
# they report `armv7-unknown-linux` / `aarch64-unknown-linux`.  Cabal takes
# `arch` and `os` for package conditionals from that string
# (`platformFromTriple`), and knows neither `armv7` nor plain `linux` as
# Android, so `arch(arm)` and `os(android)` were false in every package (e.g.
# jpeg-turbo lost its NEON sources) and `os(linux)` was true.  GHC itself
# only reads the string for `--info`, so rewriting it in the installed
# settings changes what Cabal sees for packages built with the installed
# compiler.  Hadrian configures the boot libraries before that rewrite, so
# they are configured as they always were.
#
# One place, because three must agree byte for byte: the settings rewrites
# in compiler/ghc/default.nix (hadrian) and overlays/stable-haskell.nix
# (ghc914-sh `-target`), and lib/dummy-ghc.nix, which plan-to-nix runs in
# the compiler's place (`tests.dummy-ghc-info`).  `tests.cabal-os-arch`
# checks the conditionals themselves.
#
# 32-bit ARM is `arm` (Cabal does not recognise `armv7`), and x86 is
# `i386`, as lib/dummy-ghc.nix spells it for other targets.
p:
let
  cpuName =
    if p.isAarch32 then "arm"
    else if p.parsed.cpu.name == "i686" then "i386"
    else p.parsed.cpu.name;
in "${cpuName}-${p.parsed.vendor.name}-linux-android"

# Check that the `os(...)` and `arch(...)` conditionals Cabal evaluates for a
# package agree with the platform nixpkgs says it is built for.  Cabal takes
# them from the compiler's `--info` "Target platform"; GHC >= 9.10 reported
# Android as `armv7-unknown-linux` / `aarch64-unknown-linux`, which made
# `arch(arm)` and `os(android)` false in every package (#2712).
#
# `tests.dummy-ghc-info` cannot catch that kind of bug on its own: it only
# checks that the plan-time dummy GHC agrees with the real one, and they
# agreed while both were wrong.  This builds the library with the real
# compiler, and OsArch.hs fails to compile on any disagreement.  Nothing runs
# on the target, so it works for every cross target.
{ stdenv, lib, project', haskellLib, testSrc, compiler-nix-name, evalPackages, evalSystem, testCabalProjectLocal, testInputMap }:

let
  hp = stdenv.hostPlatform;
  # Cabal's names for the host platform, as the `EXPECT_*` macros OsArch.hs
  # compares with the `CABAL_*` ones the .cabal file sets.  Cabal's
  # `os(linux)` is false for Android: its OS is `Android`, not `Linux`.
  expectOs =
    if hp.isAndroid then "ANDROID"
    else if hp.isLinux then "LINUX"
    else if hp.isWindows then "WINDOWS"
    else if hp.isDarwin then "OSX"
    else if hp.isWasi then "WASI"
    else if hp.isGhcjs then "GHCJS"
    else throw "cabal-os-arch: no expected Cabal os for ${hp.config}";
  expectArch =
    if hp.isWasm then "WASM32"
    else if hp.isGhcjs then "JAVASCRIPT"
    else if hp.isx86_64 then "X86_64"
    else if hp.isx86_32 then "I386"
    else if hp.isAarch64 then "AARCH64"
    else if hp.isAarch32 then "ARM"
    else throw "cabal-os-arch: no expected Cabal arch for ${hp.config}";

  src = evalPackages.runCommand "cabal-os-arch-src" { } ''
    cp -r ${testSrc "cabal-os-arch"} $out
    chmod -R u+w $out
    mkdir $out/include
    printf '#define EXPECT_OS_%s 1\n#define EXPECT_ARCH_%s 1\n' \
      ${expectOs} ${expectArch} > $out/include/expected.h
  '';

  project = project' {
    inherit compiler-nix-name evalSystem src;
    inputMap = testInputMap;
    cabalProjectLocal = testCabalProjectLocal;
  };

in lib.recurseIntoAttrs {
  ifdInputs = {
    inherit (project) plan-nix;
  };

  build = project.hsPkgs.cabal-os-arch.components.library;
}

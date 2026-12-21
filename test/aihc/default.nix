# Build Cabal packages with AIHC from their aihc.lock files (see lib/aihc.nix).
#
# The locks were written for aihc 1.0.2: core entries for the core libraries
# embedded in aihc, Hackage entries (taken from aihc's own happy lock) with
# the archive and cabal-file hashes that become fixed-output fetches.  To
# plan a lock again, run `aihc build . --update` in the package directory.
#
# aihc does not depend on the GHC under test, so `compiler-nix-name` is
# unused; every compiler's test set evaluates to the same derivations.
{ stdenv, lib, haskell-nix, haskellLib, testSrc, compiler-nix-name, evalPackages }:

let
  hello = haskell-nix.aihcPackage {
    name = "aihc-hello";
    src = testSrc "aihc/hello";
  };

  deps = haskell-nix.aihcPackage {
    name = "aihc-deps";
    src = testSrc "aihc/deps";
  };

in lib.recurseIntoAttrs {
  # The release executable exists only for these systems, and aihc generates
  # native code only for them.
  meta.disabled = haskellLib.isCrossHost
    || !builtins.elem stdenv.hostPlatform.system [ "aarch64-darwin" "x86_64-linux" ];

  run = stdenv.mkDerivation {
    name = "aihc-test";

    buildCommand = ''
      printf "checking the aihc hello world... " >& 2
      [ "$(${hello}/bin/aihc-hello)" = "Hello from AIHC" ]
      echo ok >& 2

      printf "checking the aihc build with containers and mtl... " >& 2
      [ "$(${deps}/bin/aihc-deps)" = '[("brown",1),("dog",1),("end",1),("fox",1),("jumps",1),("lazy",1),("over",1),("quick",1),("the",3)]' ]
      echo ok >& 2

      touch $out
    '';

    passthru = {
      inherit hello deps;
      # Per-package store entries of the `deps` lock.
      inherit (deps) packages;
    };
  };
}

# Test backpack
{ stdenv, lib, haskellLib, cabalProject', testSrc, compiler-nix-name, evalPackages, evalSystem, testCabalProjectLocal, testInputMap }:

let
  project = cabalProject' {
    inherit compiler-nix-name evalSystem;
    src = testSrc "backpack";
    inputMap = testInputMap;
    cabalProjectLocal = testCabalProjectLocal
      + lib.optionalString (haskellLib.isCrossHost && stdenv.hostPlatform.isAarch64) ''
        constraints: text -simdutf, text source
    '';
  };

  # The v2 (slice) builder materialises the `+` instantiated units of
  # `greeter` inside the consuming slice; check that works for a library
  # from another package.  For a stable-haskell compiler `project` already
  # is v2.
  projectV2 = project.appendModule { builderVersion = 2; };

  mixins = project.hsPkgs.backpack.components.exes.backpack-mixins;
in lib.recurseIntoAttrs {
  ifdInputs = { inherit (project) plan-nix; };
  build = project.hsPkgs.backpack.components.exes.backpack;
  build-mixins = mixins;
  build-mixins-v2 = projectV2.hsPkgs.backpack.components.exes.backpack-mixins;

  # Both instances of `greeter` must be linked, each with its own `Name`.
  # The output is compared without `\r`: a Windows executable ends its
  # lines with `\r\n`.
  run-mixins = stdenv.mkDerivation {
    name = "backpack-mixins-test";
    buildCommand = ''
      printf 'Hello, world!\nHello, backpack!\n' > expected
      tr -d '\r' < ${haskellLib.check mixins}/test-stdout | diff -u expected -
      touch $out
    '';
    meta.platforms = lib.platforms.all;
    passthru = { inherit project; };
  };
}

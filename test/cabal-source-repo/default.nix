{ stdenv, lib, cabalProject', haskellLib, testSrc, compiler-nix-name, evalPackages, evalSystem, buildPackages, testCabalProjectLocal, testInputMap }:

with lib;

let
  project = cabalProject' {
    inherit compiler-nix-name evalSystem;
    src = testSrc "cabal-source-repo";
    inputMap = testInputMap;
    cabalProjectLocal = testCabalProjectLocal
      + lib.optionalString (haskellLib.isCrossHost && stdenv.hostPlatform.isAarch64) ''
        constraints: text -simdutf, text source
    '';
  };
  packages = project.hsPkgs;

  # The same project with a wrong `--sha256` comment, corrected by a
  # `sha256map` entry, which wins over the comment (#2305).  The fetch is a
  # fixed-output derivation, so with the right hash it is the very source
  # the project above uses.
  location = "https://github.com/ican-group/haskell.nix.git";
  tag = "bc01ebc05a8105035c9449943046b46c8364b932";
  sha256 = "003lm3pm024vhbfmii7xcdd9v2rczpflxf7gdl2pyxia7p014i8z";
  wrongSha256 = "0000000000000000000000000000000000000000000000000000";
  projectSha256map = cabalProject' {
    inherit compiler-nix-name evalSystem;
    src = testSrc "cabal-source-repo";
    cabalProject = builtins.replaceStrings [ sha256 ] [ wrongSha256 ]
      (builtins.readFile ./cabal.project);
    sha256map.${location}.${tag} = sha256;
    inputMap = testInputMap;
    cabalProjectLocal = testCabalProjectLocal
      + lib.optionalString (haskellLib.isCrossHost && stdenv.hostPlatform.isAarch64) ''
        constraints: text -simdutf, text source
    '';
  };
in lib.recurseIntoAttrs {
  ifdInputs = {
    inherit (project) plan-nix;
    plan-nix-sha256map = projectSha256map.plan-nix;
  };
  run = stdenv.mkDerivation {
    name = "cabal-source-repo-test";

    buildCommand = ''
      exe="${packages.use-cabal-simple.components.exes.use-cabal-simple.exePath}"

      printf "checking whether executable runs... " >& 2
      cat ${haskellLib.check packages.use-cabal-simple.components.exes.use-cabal-simple}/test-stdout

      touch $out
    '';

    meta = rec {
      platforms = lib.platforms.all;
      broken = stdenv.hostPlatform.isGhcjs && __compareVersions buildPackages.haskell-nix.compiler.${compiler-nix-name}.version "9.6.1" >= 0;
      disabled = broken;
    };

    passthru = {
      # Attributes used for debugging with nix repl
      inherit packages;
    };
  };

  # The project builds with the wrong comment because `sha256map` wins.
  run-sha256map = stdenv.mkDerivation {
    name = "cabal-source-repo-sha256map-test";

    buildCommand = ''
      printf "checking whether executable runs... " >& 2
      cat ${haskellLib.check projectSha256map.hsPkgs.use-cabal-simple.components.exes.use-cabal-simple}/test-stdout

      touch $out
    '';

    meta = rec {
      platforms = lib.platforms.all;
      broken = stdenv.hostPlatform.isGhcjs && __compareVersions buildPackages.haskell-nix.compiler.${compiler-nix-name}.version "9.6.1" >= 0;
      disabled = broken;
    };
  };
}

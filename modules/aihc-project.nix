# The options of `aihcProject'` (and of `project'` with
# `compiler-nix-name = "aihc"`), beyond those of project-common.nix.
#
# `compiler-nix-name` is not declared here: in `project'` it is declared by
# cabal-project.nix and stack-project.nix, and `aihcProject'` declares it
# itself (see lib/aihc-project.nix).
{ lib, config, pkgs, ... }:
with lib;
with types;
{
  _file = "haskell.nix/modules/aihc-project.nix";
  options = {
    lockFile = mkOption {
      type = nullOr (either path str);
      default = null;
      defaultText = literalExpression ''"''${evalSrc}/aihc.lock"'';
      description = ''
        The `aihc.lock` file that gives the plan of an AIHC project: one
        list of packages for each platform, with the hashes of the Hackage
        releases.  Make or refresh it with the `aihcLock.update` app of the
        project (`aihc plan . --update`) and commit it.
      '';
    };
    aihc = mkOption {
      type = nullOr package;
      default = null;
      defaultText = literalExpression "pkgs.buildPackages.haskell-nix.aihc-bin";
      description = ''
        The aihc compiler.  It runs on the build platform.  By default it is
        the prebuilt aihc release (`haskell-nix.aihc-bin`), or with
        `aihcFromSource` aihc built from source by GHC.
      '';
    };
    aihcFromSource = mkOption {
      type = bool;
      default = false;
      description = ''
        Use aihc built from source by GHC (`haskell-nix.aihcFromSource`, with
        the project's `evalSystem`) instead of the prebuilt release.  That is
        a cabal project, so evaluation then needs import from derivation.
      '';
    };
    buildToolsFromSource = mkOption {
      type = bool;
      default = false;
      description = ''
        Build happy, alex and hsc2hs with haskell.nix (and GHC) instead of
        taking them from nixpkgs.  Evaluation then needs import from
        derivation.
      '';
    };
    buildFlags = mkOption {
      type = listOf str;
      default = [ "-O1" ];
      description = "The aihc options for each package build, such as the optimization level.";
    };
    localBuildFlags = mkOption {
      type = listOf str;
      default = [];
      example = [ "-Wall" "-Werror" ];
      description = ''
        The aihc options for the project's own packages only, such as
        warning options.  Changing them does not rebuild the dependencies.
      '';
    };
    systemLibraries = mkOption {
      type = listOf package;
      default = [];
      example = literalExpression "[ pkgs.zlib ]";
      description = "The C libraries that the packages link (for instance through `extra-libraries`).";
    };
    buildTools = mkOption {
      type = attrsOf (nullOr package);
      default = {};
      example = literalExpression "{ happy = null; }";
      description = ''
        Overrides for the Haskell build tools that aihc runs on `.y`, `.x`
        and `.hsc` sources: `happy`, `alex` and `hsc2hs`.  By default they
        are nixpkgs' builds (see also `buildToolsFromSource`).  `null`
        leaves a tool out.
      '';
    };
    packageDirs = mkOption {
      type = attrsOf str;
      default = {};
      example = { my-lib = "libs/my-lib"; };
      description = ''
        The directory (relative to `src`) of each local package of the lock
        that is not in `src` itself, in a directory of its own name, or in
        a plain directory of the `packages:` field of `cabal.project`.
      '';
    };
    lockTargets = mkOption {
      type = listOf str;
      default = [ "apple-arm64" "linux-amd64" ];
      description = ''
        The aihc targets whose plans the `aihcLock.update` app writes to the
        lock.  The default is every native target of aihc, so one run
        covers each system a flake builds on.
      '';
    };
  };
}

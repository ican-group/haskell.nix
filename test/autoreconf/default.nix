# A `build-type: Configure` package whose source has `configure.ac` but no
# generated `configure` (as when it comes from git rather than from a
# Hackage sdist).  haskell.nix runs `autoreconf` for it (`package.autoreconf`,
# see modules/package.nix), so `configure` exists when Setup configures the
# package, and the `.buildinfo` it writes defines the CPP flag the test-suite
# checks for (#778).  Without `autoreconf` the build fails with "configure
# script not found".
{ lib, stdenv, buildPackages, project', testSrc, compiler-nix-name, evalPackages, evalSystem }:

let
  mkProject = builderVersion: project' {
    inherit compiler-nix-name evalSystem builderVersion;
    src = testSrc "autoreconf";
  };

  # Stable-haskell `-target` cross compilers only work with the v2 builder
  # (see the `builderVersion` default in modules/cabal-project.nix).
  onlyV2 = buildPackages.haskell-nix.compiler.${compiler-nix-name}.emptyGlobalPackageDb or false;

  projects = { v2 = mkProject 2; } // lib.optionalAttrs (!onlyV2) { v1 = mkProject 1; };

  pkgOf = p: p.hsPkgs.autoreconf-test;

  # Where the test-suite cannot run, building the library still shows that
  # `configure` was made and run.
  canRun = stdenv.buildPlatform.canExecute stdenv.hostPlatform;

in lib.recurseIntoAttrs ({
  ifdInputs = lib.mapAttrs' (v: p: lib.nameValuePair "plan-nix-${v}" p.plan-nix) projects;
} // lib.mapAttrs' (v: p: lib.nameValuePair "run-${v}"
    (if canRun
      then (pkgOf p).checks.test
      else (pkgOf p).components.library))
  projects)

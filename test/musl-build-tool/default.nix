# On musl, TH code that uses C++ needs the musl libstdc++ on LD_LIBRARY_PATH
# (the `th-dlls` test covers that).  It has to be set for ghc only: in the
# environment of the whole build it also reaches the build tools, and `protoc`,
# a C++ program linked with glibc, crashes when it loads the musl libstdc++.
#
# The v2 builder does not run `preBuild`, so this is a test of the v1 builder.
{ stdenv, lib, project', testSrc, compiler-nix-name, evalPackages, evalSystem, buildPackages, testCabalProjectLocal, testInputMap }:

let
  project = project' {
    inherit compiler-nix-name evalSystem;
    builderVersion = 1;
    src = testSrc "buildable";
    inputMap = testInputMap;
    cabalProjectLocal = testCabalProjectLocal;
    modules = [{
      packages.buildable-test.components.exes.builds = {
        build-tools = [ buildPackages.protobuf ];
        preBuild = ''
          protoc --version
        '';
      };
    }];
  };

in lib.recurseIntoAttrs {
  meta.disabled = !stdenv.hostPlatform.isMusl
    # The stable-haskell compilers only work with the v2 builder.
    || (buildPackages.haskell-nix.compiler.${compiler-nix-name}.isStableHaskell or false);

  ifdInputs = {
    inherit (project) plan-nix;
  };

  run = project.hsPkgs.buildable-test.components.exes.builds;
}

# A file in the shape Cabal2Nix (nix-tools/nix-tools/lib-cabal2nix/Cabal2Nix.hs)
# writes, with each kind of package reference it generates, for checking
# that a committed plan's Cabal2Nix data rehydrates to the same values.
{ system, compiler, flags, pkgs, hsPkgs, pkgconfPkgs, errorHandler, config, ... }:
{
  flags = {};
  package = {
    specVersion = "3.0";
    identifier = { name = "shapes"; version = "0.1"; };
    setup-depends = [
      (hsPkgs.pkgsBuildBuild.base or (pkgs.pkgsBuildBuild.base or (errorHandler.setupDepError "base")))
      (hsPkgs.pkgsBuildBuild."cabal-doctest".components.sublibs.inner or (errorHandler.setupDepError "cabal-doctest:inner"))
    ];
  };
  components = {
    "library" = {
      depends = [
        (hsPkgs."base" or (errorHandler.buildDepError "base"))
        (hsPkgs."other".components.sublibs.sub or (errorHandler.buildDepError "other:sub"))
        (hsPkgs."missing" or (errorHandler.buildDepError "missing"))
      ];
      libs = [
        (pkgs."z" or (errorHandler.sysDepError "z"))
        (pkgs."nope" or (errorHandler.sysDepError "nope"))
      ];
      pkgconfig = [
        [ (pkgconfPkgs."glib-2.0" or (errorHandler.pkgConfDepError "glib-2.0")) ]
      ];
      build-tools = [
        (hsPkgs.pkgsBuildBuild.happy-lib.components.exes.happy or (pkgs.pkgsBuildBuild.happy or (errorHandler.buildToolDepError "happy-lib:happy")))
        (hsPkgs.pkgsBuildBuild.alex.components.exes.alex or (pkgs.pkgsBuildBuild.alex or (errorHandler.buildToolDepError "alex:alex")))
      ];
      buildable = if system.isWindows then false else true;
    };
  };
}

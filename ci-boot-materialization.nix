# The tools haskell.nix builds GHC with (alex, happy and hscolour: the
# `bootPkgs` of each compiler, see overlays/bootstrap.nix) are planned with
# materialized plans (./materialized), so evaluating a GHC needs no IFD.
# Nothing else checks those plans, so a stale one would go unnoticed (#525).
#
# `pkgs` must have `haskell-nix.checkMaterialization = true`: every
# materialized plan these tools use is then also computed from scratch and
# compared with the materialized copy, and evaluating a tool fails (with an
# `updateMaterialized` hint) when they differ.  The jobs are the tools
# themselves, so a passing check also builds them.  Being a separate nixpkgs
# instance, it leaves the derivations of every other job unchanged.
{ pkgs, compiler-nix-names }:
let
  inherit (pkgs) lib;
  bootToolsOf = p: compiler-nix-name:
    lib.recurseIntoAttrs (lib.filterAttrs
      (name: _: builtins.elem name [ "alex" "happy" "hscolour" ])
      (p.buildPackages.haskell-nix.compiler.${compiler-nix-name}.bootPkgs or
        (throw "ci-boot-materialization: ${compiler-nix-name} has no `bootPkgs`")));
  forTarget = p: lib.recurseIntoAttrs (lib.genAttrs compiler-nix-names (bootToolsOf p));
in lib.recurseIntoAttrs {
  native = forTarget pkgs;
  # overlays/bootstrap.nix can pick different tools by target platform (for
  # instance a different alex for ghcjs), so check a cross target's as well.
  ghcjs = forTarget pkgs.pkgsCross.ghcjs;
}

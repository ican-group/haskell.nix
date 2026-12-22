# The native part of `ci.nix` for one system, for `update-internal-plans`
# (scripts/update-internal-plans.nix): evaluated with
# HASKELL_NIX_COLLECT_PLANS=1, every project that uses plans shipped with
# haskell.nix (hackage tools and packages, hadrian) traces its plan.
{ haskellNix ? ../., system, evalSystem ? builtins.currentSystem }:
let
  ci = import (haskellNix + "/ci.nix") { ifdLevel = 3; inherit system evalSystem; };
  recurse = x: x // { recurseForDerivations = true; };
in recurse (builtins.mapAttrs (_: compilers:
    recurse (builtins.mapAttrs (_: c: c.native or {}) (builtins.removeAttrs compilers [ "recurseForDerivations" ])))
  (builtins.removeAttrs ci [ "recurseForDerivations" ]))

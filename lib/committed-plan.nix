# Pure helpers for committed plans (the `plans` project option), used by
# lib/load-cabal-plan.nix and overlays/haskell.nix, and tested on their own
# by test/committed-plans.
{ lib }:
let
  inherit (builtins) isAttrs isList elemAt head length storeDir;
in rec {
  # Evaluating a Cabal2Nix file with these as `errorHandler` (and empty
  # `hsPkgs`, `pkgconfPkgs` and `pkgs`) leaves each reference it makes to
  # another package as a `{ __hn = <errorHandler function>; name; }` marker.
  markerHandler = lib.genAttrs
    [ "buildDepError" "sysDepError" "pkgConfDepError" "exeDepError"
      "legacyExeDepError" "setupDepError" "buildToolDepError" ]
    (k: name: { __hn = k; inherit name; });

  # A Cabal2Nix function (the imported file) as plain data.  Its `os(..)`,
  # `arch(..)`, `impl(..)` and `flag(..)` conditions are answered by `args`
  # (`system`, `compiler`, `flags`), which is all a plan fixes.
  # The flags are the plan's on top of the file's defaults (its `flags`):
  # plan-to-nix writes one `cabal-files/<name>.nix` per package name, so with
  # two versions of a package in a plan, one version's entry can lack a flag
  # the file tests.  The solved plan errors only if that is forced (it never
  # is for a unit that builds); serializing forces everything.
  serializeCabal2nixFn = f: args:
    let call = flags: f (args // {
          inherit flags;
          hsPkgs = {}; pkgconfPkgs = {}; pkgs = { inherit lib; };
          errorHandler = markerHandler;
        });
        c = call ((call args.flags).flags or {} // args.flags);
    in { inherit (c) package components; }
      // lib.optionalAttrs (c ? package-description-override) { inherit (c) package-description-override; }
      // lib.optionalAttrs (c ? cabal-generator) { inherit (c) cabal-generator; };

  # The inverse, given the package's module `args`: each marker becomes the
  # expression Cabal2Nix writes for that kind of reference
  # (nix-tools/nix-tools/lib-cabal2nix/Cabal2Nix.hs, the `ToNixExpr`
  # instances), fallbacks included.
  rehydrate = args:
    let
      e = args.errorHandler;
      resolve = m:
        let
          n = m.name;
          parts = lib.splitString ":" n;
          qualified = length parts == 2;
          pkg = head parts;
          comp = elemAt parts 1;
        in
        if m.__hn == "sysDepError" then args.pkgs.${n} or (e.sysDepError n)
        else if m.__hn == "pkgConfDepError" then args.pkgconfPkgs.${n} or (e.pkgConfDepError n)
        else if m.__hn == "buildDepError" then
          (if qualified
            then args.hsPkgs.${pkg}.components.sublibs.${comp} or (e.buildDepError n)
            else args.hsPkgs.${n} or (e.buildDepError n))
        else if m.__hn == "buildToolDepError" then
          # Always `pkg:exe`; the nixpkgs fallback is by the exe's name.
          (if qualified
            then args.hsPkgs.pkgsBuildBuild.${pkg}.components.exes.${comp}
                   or (args.pkgs.pkgsBuildBuild.${comp} or (e.buildToolDepError n))
            else e.buildToolDepError n)
        else if m.__hn == "setupDepError" then
          # A sub-library has no nixpkgs fallback.
          (if qualified
            then args.hsPkgs.pkgsBuildBuild.${pkg}.components.sublibs.${comp} or (e.setupDepError n)
            else args.hsPkgs.pkgsBuildBuild.${n} or (args.pkgs.pkgsBuildBuild.${n} or (e.setupDepError n)))
        else if m.__hn == "legacyExeDepError" then args.hsPkgs.${n} or (e.legacyExeDepError n)
        else e.${m.__hn} n;
      go = v:
        if isAttrs v then (if v ? __hn then resolve v else builtins.mapAttrs (_: go) v)
        else if isList v then map go v
        else v;
    in go;

  # ── Store paths in planning inputs ──
  # Store paths in project text (haskell.nix's own repositories are `file:`
  # store paths) differ with the eval system and with nixpkgs.
  storePathRegex = "(${storeDir}/[a-z0-9]{32}-([^/[:space:]\"']*))";
  splitStorePaths = t: builtins.split storePathRegex (builtins.unsafeDiscardStringContext t);
  # The text with the hashes of its store paths masked (for fingerprints).
  maskStorePaths = t: if t == null then null else lib.concatStrings (map (x:
      if isList x then "${storeDir}/<hash>-${elemAt x 1}" else x)
    (splitStorePaths t));
  # A function mapping the store paths in a string (a committed plan's
  # repository URI) to those in `texts` (this evaluation's project text): a
  # path that is in the texts is kept; a missing one is replaced by the one
  # path of the same name; with several of that name it cannot tell and
  # throws.  `hint` says how to update the plan.
  mkRenameStorePaths = { texts, hint ? "" }:
    let
      found = lib.unique (lib.concatMap (t: map head (builtins.filter isList (splitStorePaths t)))
        (builtins.filter (t: t != null) texts));
      byName = builtins.groupBy (p: elemAt (builtins.match "${storeDir}/[a-z0-9]{32}-(.*)" p) 0) found;
    in t: lib.concatStrings (map (x:
        if !isList x then x
        else let full = head x; candidates = byName.${elemAt x 1} or []; in
          if builtins.elem full found || candidates == [] then full
          else if length candidates == 1 then head candidates
          else throw ("haskell.nix: the committed plan names ${full}, which is not in this project's"
            + " cabal.project text, and the text has ${toString (length candidates)} store paths of that name ("
            + lib.concatStringsSep ", " candidates + "), so it cannot tell which one it is.  Update the plan with: ${hint}"))
      (splitStorePaths t));
}

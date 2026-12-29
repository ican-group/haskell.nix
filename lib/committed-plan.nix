# Pure helpers for committed plans (the `plans` project option), used by
# overlays/haskell.nix, and tested on their own by test/committed-plans.
{ lib }:
let
  inherit (builtins) isList elemAt head length storeDir;
in rec {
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

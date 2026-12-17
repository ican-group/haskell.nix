pkgs:
with builtins; let
  spdxJson = pkgs.buildPackages.spdx-license-list-data.json or pkgs.buildPackages.spdx-license-list-data;
  materialized' = ../../materialized + "/spdx-${spdxJson.version}";
  # A materialized copy is a source path, so reading it needs no IFD at all
  # (this keeps `allow-import-from-derivation = false` working, see #1474).
  # The `spdx-json` wrapper only gives `materialize` a derivation with the same
  # layout as the materialized copy, so `checkMaterialization` can compare them.
  # When there is no copy for this version (a new nixpkgs), read `licenses.json`
  # straight from the nixpkgs output instead of from the wrapper.  The nixpkgs
  # output can be substituted from cache.nixos.org, while the wrapper is in no
  # cache and would need a local build during evaluation (see #2734).
  licensesDir =
    if pathExists materialized'
      then pkgs.buildPackages.haskell-nix.materialize {
          materialized = materialized';
        } (pkgs.buildPackages.runCommand "spdx-json" { inherit (spdxJson) version; } ''
          mkdir $out
          cp ${spdxJson}/json/licenses.json $out
        '')
      else "${spdxJson}/json";
  licensesJSON = fromJSON (replaceStrings
      [ "\\u0026" "\\u0027" "\\u003d" ]
      [ "&" "'" "=" ]
      (readFile "${licensesDir}/licenses.json")
    );
  dropFour = s: substring 0 (stringLength s - 4) s;
  toSpdx = lic: with lic;
            { spdxId    = licenseId;
              shortName = licenseId;
              fullName  = name;
              url       = dropFour detailsUrl + "html";
              free      = isOsiApproved || lic.isFsfLibre or false;
            };
  toNamedValue = lic: { name = lic.spdxId; value = lic; };
in

listToAttrs (map (l: toNamedValue (toSpdx l)) licensesJSON.licenses)

{ lib, config, pkgs, haskellLib, ... }:
let
  inherit (config) name version;
  fullName = name + lib.optionalString (version != "latest") "-${version}";
  # The project text, as `src` has it (the script's text is unchanged, so
  # its derivation is too).
  projectText = ''
    extra-packages: ${fullName}
    optional-packages: ./*
  '';
in {
  _file = "haskell.nix/modules/hackage-project.nix";
  options = {
    version = lib.mkOption {
      type = lib.types.str;
      default = "latest";
      description = ''Version of the hackage package to use (defaults to "latest")'';
    };
  };
  config = {
    # The package is an `extra-packages` here, but `shellFor` should not
    # build it for the shell as it would for a project's `extra-packages`.
    shell.includeExtraPackages = lib.mkDefault false;
    # The plans haskell.nix ships for the hackage tools and packages its CI
    # uses (`nix run .#update-internal-plans`); see `shippedPlans`.
    shippedPlans = lib.mkDefault (../plans/hackage + "/${name}");
    # Given as text too, so that evaluating the project (and finding a
    # committed or shipped plan) does not build `src` to read it.
    cabalProject = lib.mkDefault projectText;
    src = lib.mkDefault {
      outPath =
        config.evalPackages.runCommand "from-hackage-${fullName}" {} ''
          mkdir $out
          echo "extra-packages: ${fullName}" > $out/cabal.project
          # The stable-haskell cabal fork rejects a project with neither
          # `packages:` nor `optional-packages:` (Cabal-7168).  A hackage tool
          # has no local packages, so give it an `optional-packages:` glob that
          # matches nothing here — it satisfies the check without adding any
          # package (UnitId-neutral).
          echo "optional-packages: ./*" >> $out/cabal.project
        '';
      # Disable git cleanSourceWith filtering
      filterPath = { path, ... }: path;
    };
  };
}

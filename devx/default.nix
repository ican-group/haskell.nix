# Layered dev shells ("devx") for CI: a GHC, cabal, the common C libraries
# and, for `-iog` shells, the libraries and tools Cardano projects need.
# Each shell is published as an OCI artifact whose layers (base, ghc, iog,
# env) are shared with the other shells that use them, so a runner downloads
# a GHC once per compiler rather than once per shell
# (.github/workflows/devx.yml, .github/actions/devx).
#
# The package set is built the way ci.nix builds it, so the shells use the
# very GHC derivations Hydra already builds for CI; the shells use their
# `.small` variant (no profiling libraries or docs).
{ haskellNix, system, evalSystem ? "x86_64-linux" }:
let
  inherit (haskellNix.inputs.nixpkgs) lib;
  config = import ./config.nix;
  nixpkgsArgs = import ../ci-nixpkgs-args.nix { inherit haskellNix lib; };
  pkgs = import haskellNix.inputs.nixpkgs-unstable (nixpkgsArgs // { inherit system; });

  compilerFor = c: pkgs.haskell-nix.compiler.${pkgs.haskell-nix.resolve-compiler-name c};
  # A hadrian GHC's `.small` is its split build's `out` output; others build
  # it separately.
  smallOf = ghc: ghc.small or ghc;
  # One cabal for every shell on a system: haskell.nix's own (the
  # stable-haskell fork, built with nixpkgs' GHC), which Hydra builds anyway.
  v2-cabal-install = pkgs.pkgsBuildBuild.haskell-nix.v2-cabal-install;
  # On macOS the cabal binary links its Haskell libraries statically but
  # keeps their store paths as strings (the install directories of the
  # generated Paths_* modules).  Those make the libraries, and through them
  # the nixpkgs GHC that built them (about 2.9 GiB with its docs), part of
  # every shell.  Nothing uses the paths at run time, so drop them, as
  # nixpkgs' justStaticExecutables does.  (remove-references-to re-signs
  # the binary on macOS.)  The Linux binary has no such references.
  cabal =
    if !pkgs.stdenv.hostPlatform.isDarwin then v2-cabal-install
    else pkgs.runCommand "${v2-cabal-install.name}-without-library-references" {
      nativeBuildInputs = [ pkgs.buildPackages.removeReferencesTo ];
      inherit (v2-cabal-install) meta;
    } ''
      cp -r ${v2-cabal-install} $out
      chmod -R u+w $out
      libs=$(grep -aho '/nix/store/[a-z0-9]\{32\}-[A-Za-z0-9._+-]*-lib-[A-Za-z0-9._+-]*' -r $out | sort -u)
      echo "removing references to:" $libs
      find $out -type f | while read -r f; do
        for lib in $libs; do remove-references-to -t "$lib" "$f"; done
      done
      $out/bin/cabal --numeric-version
    '';
  iog = import ./iog.nix { inherit pkgs; };

  # The inputs every shell has (shell.nix adds the same ones).
  baseRoots = [
    pkgs.stdenv
    pkgs.bash
    cabal
    pkgs.stdenv.cc.cc.lib
    pkgs.curl
    pkgs.cacert
    (lib.getDev pkgs.openssl)
    (lib.getDev pkgs.pcre2)
    (lib.getDev pkgs.zlib)
    pkgs.pkg-config
    pkgs.perl
    pkgs.which
  ];

  # A layer is named by a small derivation that refers to its roots.  With
  # their `dev`, `bin` and `lib` outputs: a shell's build inputs bring those
  # in (stdenv picks `dev` for buildInputs, which propagates the rest).
  mkLayer = name: parents: roots: {
    inherit name parents;
    marker = pkgs.writeTextFile {
      name = "devx-layer-${name}";
      text = lib.concatMapStrings (r: "${r}\n")
        (lib.unique (lib.concatMap (r: [ r (lib.getDev r) (lib.getBin r) (lib.getLib r) ]) roots));
    };
  };

  base = mkLayer "base" [] baseRoots;
  iogLayer = mkLayer "iog" [ "base" ] iog.buildInputs;
  ghcLayer = c: mkLayer "ghc-${c}" [ "base" ] [ (smallOf (compilerFor c)) ];

  variants = c: {
    ${c} = { iog = false; layers = [ base (ghcLayer c) ]; };
    "${c}-iog" = { iog = true; layers = [ base (ghcLayer c) iogLayer ]; };
  };

  shellSpecs = lib.concatMapAttrs (c: _:
    lib.mapAttrs (_: v: v // { compiler = c; }) (variants c))
    (lib.genAttrs config.compilers (_: null));

  shells = lib.mapAttrs (name: spec: import ./shell.nix {
    inherit pkgs name cabal;
    ghc = smallOf (compilerFor spec.compiler);
    iog = if spec.iog then iog else null;
  }) shellSpecs;

  envs = lib.mapAttrs (_: shell: import ./env-script.nix { inherit pkgs shell; }) shells;

  bundles = lib.mapAttrs (name: spec:
    let full = compilerFor spec.compiler;
    in import ./bundle.nix {
      inherit pkgs name;
      inherit (spec) layers iog;
      inherit (config) maxEnvLayerNarSize;
      compiler-nix-name = spec.compiler;
      env = envs.${name};
      # The full GHC must not sneak back in (e.g. through a tool that keeps
      # the GHC it was built with).
      forbidden = lib.optionals (smallOf full != full)
        ([ full ] ++ lib.optionals (full ? split-build) [ full.split-build.prof full.split-build.doc ]);
    }) shellSpecs;
  # This system's shells, for the publishing workflow: a Hydra build product,
  # so the workflow can read it without Nix.
  catalogue = pkgs.runCommand "devx-catalogue-${system}" {
    json = builtins.toJSON {
      inherit system;
      shells = lib.mapAttrs (_: spec: { inherit (spec) compiler iog; }) shellSpecs;
    };
    passAsFile = [ "json" ];
  } ''
    mkdir -p $out/nix-support
    cp $jsonPath $out/catalogue.json
    echo "file catalogue $out/catalogue.json" > $out/nix-support/hydra-build-products
  '';
in {
  inherit pkgs shells envs bundles catalogue;
  layers = { inherit base; iog = iogLayer; } // lib.genAttrs config.compilers ghcLayer;
  hydraJobs = bundles // {
    inherit catalogue;
    required = pkgs.releaseTools.aggregate {
      name = "devx-${system}";
      constituents = lib.attrValues bundles;
    };
  };
}

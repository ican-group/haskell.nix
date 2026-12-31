# AIHC, the AI written Haskell compiler
# (https://github.com/ai-haskell-compiler/aihc).
#
#   haskell-nix.aihc            -- aihc built from source by GHC (haskell.nix project)
#   haskell-nix.aihc-bin        -- the prebuilt release executable (the default
#                                  of aihcPackage and aihcProject: no IFD)
#   haskell-nix.aihcFromSource  -- `aihc` with a different GHC / project arguments
#   haskell-nix.aihcLib         -- the lock driven builder (see lib/aihc.nix)
#   haskell-nix.aihc-core-libs  -- the core libraries installed into an aihc store
#   haskell-nix.aihcPackage     -- build the executables of a Cabal package
#                                  from its aihc.lock
#
# aihc is not GHC compatible (own solver, own store, never runs Setup.hs), so
# it is not a `compiler-nix-name`.  Packages are built from an `aihc.lock`
# instead; see lib/aihc.nix.
final: prev:
let
  inherit (final) lib;

  # Keep this in step with lazy-inputs/aihc.
  version = "1.4.1";

  # The release has executables for these two systems only.  The hashes are
  # from the SHA256SUMS file of the release.  The Linux executable is static
  # and the macOS one links only system libraries, so neither needs patching.
  releaseAssets = {
    aarch64-darwin = {
      target = "apple-arm64";
      sha256 = "0693b06c38ff677b999eb3a8a6f4a53228b2b2376d28dec7de34fe4159a28964";
    };
    x86_64-linux = {
      target = "linux-amd64";
      sha256 = "a96c0081cfac0177bc41b5e3179ff2eadf53f736da6b46ebc97f880994df762d";
    };
  };

  aihc-bin =
    let asset = releaseAssets.${final.stdenv.hostPlatform.system}
          or (throw "aihc-bin: the aihc ${version} release has no executable for ${final.stdenv.hostPlatform.system}; use haskell-nix.aihc");
    in final.stdenvNoCC.mkDerivation {
      pname = "aihc-bin";
      inherit version;
      src = final.fetchurl {
        url = "https://github.com/ai-haskell-compiler/aihc/releases/download/v${version}/aihc-${version}-${asset.target}.gz";
        inherit (asset) sha256;
      };
      # The asset is the gzipped executable, not a tarball.
      dontUnpack = true;
      dontConfigure = true;
      dontBuild = true;
      dontFixup = true;
      installPhase = ''
        runHook preInstall
        mkdir -p $out/bin
        gzip -dc $src > $out/bin/aihc
        chmod 755 $out/bin/aihc
        runHook postInstall
      '';
      doInstallCheck = true;
      installCheckPhase = ''
        $out/bin/aihc --version | grep -F 'aihc ${version}'
      '';
      meta = {
        description = "Prebuilt aihc ${version} from the GitHub release";
        homepage = "https://github.com/ai-haskell-compiler/aihc";
        license = lib.licenses.unlicense;
        platforms = builtins.attrNames releaseAssets;
        mainProgram = "aihc";
      };
    };

  # aihc built by GHC from cabal.project.ghc-compat (aihc's own GHC CI
  # recipe: aihc, aihc-resolve, aihc-tc and their Hackage dependencies).
  #
  # The release embeds the core-libs sources in the executable (flag
  # `embed-core-libs`, Template Haskell `embedDir` of
  # `libs/package-plan/core-libs`) so it needs no checkout at run time.  In
  # the repository that directory is a symlink to the top level `core-libs`,
  # outside the `aihc` package, so make a copy of just the `aihc` package with
  # the files in its place and swap that in as the package's source.
  aihcFromSource = { compiler-nix-name ? "ghc912", evalSystem ? final.stdenv.buildPlatform.system, ... }@args:
    let
      src = final.haskell-nix.sources.aihc;
      aihcPackageSrc = final.buildPackages.runCommand "aihc-${version}-package-src" {} ''
        cp -r ${src}/bin/aihc $out
        chmod -R u+w $out
        rm $out/libs/package-plan/core-libs
        cp -r ${src}/core-libs $out/libs/package-plan/core-libs
      '';
      project = final.haskell-nix.cabalProject' ({
        name = "aihc";
        inherit src compiler-nix-name evalSystem;
        # cabal.project.ghc-compat turns `embed-core-libs` off (a checkout
        # has the symlink, not the files).  A later `flags: +embed-core-libs`
        # stanza (as in `cabalProjectLocal`) does not override it, so flip it
        # in the text.
        cabalProject = builtins.replaceStrings
          [ "flags: -embed-core-libs" ] [ "flags: +embed-core-libs" ]
          (builtins.readFile "${src}/cabal.project.ghc-compat");
        # mkForce: the plan already sets `src` for each of aihc's components.
        modules = [{ packages.aihc.src = lib.mkForce aihcPackageSrc; }]
          ++ (args.modules or []);
      } // builtins.removeAttrs args [ "compiler-nix-name" "evalSystem" "modules" ]);
    in project.hsPkgs.aihc.components.exes.aihc // {
      inherit project;
    };

  aihc = aihcFromSource {};

  # `aihcFromSource` and the haskell.nix-built tools per eval system, so the
  # projects that share an eval system share one evaluation of each.
  aihcFromSourceFor = lib.genAttrs lib.systems.flakeExposed (evalSystem: aihcFromSource { inherit evalSystem; });
  aihcBuildToolsFor = lib.genAttrs lib.systems.flakeExposed (evalSystem:
    let tool = name: version: final.haskell-nix.tool' evalSystem "ghc912" name version;
    in {
      happy = tool "happy" "2.1.5";
      alex = tool "alex" "3.5.2.0";
      hsc2hs = tool "hsc2hs" "0.68.10";
    });

  # aihc runs on the build platform, so the default is the build platform's
  # release.
  aihcLib = args: import ../lib/aihc.nix ({ pkgs = final; aihc = final.buildPackages.haskell-nix.aihc-bin; } // args);

  # `aihcPackage { src; ... }` builds the executables of the Cabal package in
  # `src` with the plan of its aihc.lock.  The builder options of
  # lib/aihc.nix (aihc, buildFlags, systemLibraries, happy, ...) may be given
  # alongside the package options (name, src, lockFile, input, executables,
  # oneDependencyBuild).
  aihcPackage = { name ? "aihc-package", src, ... }@args:
    let
      packageArgNames = [ "name" "src" "lockFile" "input" "executables" "oneDependencyBuild" ];
    in (aihcLib (builtins.removeAttrs args packageArgNames)).buildPackage
      ({ inherit name; } // lib.getAttrs (builtins.filter (n: args ? ${n}) packageArgNames) args);
in {
  haskell-nix = prev.haskell-nix // {
    inherit aihc aihc-bin aihcFromSource aihcFromSourceFor aihcBuildToolsFor aihcLib aihcPackage;
    aihc-core-libs = (aihcLib {}).coreLibs;
  };
}

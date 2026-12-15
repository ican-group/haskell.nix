# Check that the package configs built directly from plan.json (with
# overrides merged per option, `rawPlanPackages = true`, the default) are the
# same as the ones the module system produces when every package is evaluated
# as a submodule (`rawPlanPackages = false`).
#
# The modules below exercise the different ways a project overrides packages.
# Everything in `config.packages` is compared, with derivations (component
# dependencies, sources, ...) compared by their `drvPath`, so a difference
# in any component derivation shows up too.
{ stdenv, lib, project', haskellLib, testSrc, compiler-nix-name, evalPackages, evalSystem, buildPackages, runCommand, testCabalProjectLocal, testInputMap }:

let
  modules = [
    {
      # Package has no exposed modules which causes
      #   haddock: No input file(s)
      packages.cabal-simple.doHaddock = false;
    }
    # Flags, by package name.
    { packages.aeson.flags.ordered-keymap = false; }
    # Priorities on package level (inherited) options.
    { packages.safe.ghcOptions = lib.mkForce [ "-O0" ]; }
    # Definitions whose order matters: after the plan's own (from the
    # `ghc-options` in `cabalProjectLocal` below), by name and by unit id,
    # and after the per-package rule (for the local package).
    { packages.extra.ghcOptions = [ "-O2" ]; }
    { packages.cabal-simple.configureFlags = [ "--ghc-option=-Wno-a" ]; }
    { packages.extra.components.library.buildable = lib.mkDefault false; }
    # The same inherited option on package and component level.
    {
      packages.extra.configureFlags = [ "--ghc-option=-Wno-x" ];
      packages.extra.components.library.configureFlags = [ "--ghc-option=-Wno-y" ];
    }
    # A function reading the package's own config.
    {
      packages.safe = { config, ... }: {
        components.library.ghcOptions = lib.mkIf (!config.package.isLocal) [ "-O1" ];
      };
    }
    # A function asking for `options`, which only the module system has.
    {
      packages.random = { options, lib, ... }: {
        configureFlags = lib.mkIf options.package.identifier.name.isDefined [ "--random" ];
      };
    }
    # Top level `mkMerge` and `mkIf`, and package metadata.
    {
      packages.optparse-applicative = lib.mkMerge [
        { postPatch = "echo patched"; }
        (lib.mkIf true { patches = [ (builtins.toFile "empty.patch" "") ]; })
      ];
    }
    { packages.optparse-applicative.package.license = lib.mkForce "MIT"; }
    # Component options, including a component that is not in the plan.
    { packages.cabal-simple.components.exes.cabal-simple.enableDeadCodeElimination = lib.mkForce false; }
    { packages.cabal-simple.components.tests.not-in-plan.buildable = false; }
    { packages.cabal-simple.components.library.libs = [ null ]; }
    # The same component option from several modules (the component
    # submodule sees them in its own order).
    { packages.cabal-simple.components.exes.cabal-simple.ghcOptions = [ "-fc1" ]; }
    { packages.cabal-simple.components.exes.cabal-simple.ghcOptions = [ "-fc2" ]; }
    # Overrides by unit id.
    ({ config, ... }: {
      packages = lib.genAttrs (config.package-ids-by-name.extra or []) (_: {
        doCheck = false;
        ghcOptions = [ "-fby-id" ];
      }) // lib.genAttrs (config.package-ids-by-name.cabal-simple or []) (_: {
        components.exes.cabal-simple.ghcOptions = [ "-fc-by-id" ];
      });
    })
    # `localPackages` and `projectPackages`, as attribute sets and as module
    # functions.
    { localPackages = { configureFlags = [ "--ghc-option=-Wlocal" ]; }; }
    { projectPackages = [ ({ lib, ... }: { ghcOptions = lib.mkAfter [ "-fproject" ]; }) ]; }
    # Per-package rules: one active for the local package, one never active.
    ({ config, ... }: {
      options.packages = lib.genAttrs config.package-keys (_: lib.mkOption {
        type = lib.types.submodule ({ config, ... }:
          lib.mkIf config.package.isLocal { configureFlags = [ "--ghc-option=-Wall" ]; });
      });
    })
    ({ config, ... }: {
      options.packages = lib.genAttrs config.package-keys (_: lib.mkOption {
        type = lib.types.submodule ({ config, ... }:
          lib.mkIf (config.package.identifier.name == "no-such-package") { enableShared = false; });
      });
    })
  ];

  projectWith = extraModules: project' {
    inherit compiler-nix-name evalSystem;
    src = testSrc "cabal-simple";
    inputMap = testInputMap;
    cabalProjectLocal = testCabalProjectLocal
      + lib.optionalString (haskellLib.isCrossHost && stdenv.hostPlatform.isAarch64) ''
        constraints: text -simdutf, text source
    '' + ''
      package extra
        ghc-options: -fno-omit-yields
    '';
    modules = modules ++ extraModules;
  };

  raw = projectWith [];
  viaModules = projectWith [ { rawPlanPackages = false; } ];

  # A JSON-able view of a value: derivations by their `drvPath`, string
  # contexts discarded (so that nothing needs building), errors as `<error>`.
  normalize = depth: v:
    let t = builtins.tryEval v; x = t.value; in
    if !t.success then "<error>"
    else if lib.isDerivation x then
      (let d = builtins.tryEval (builtins.unsafeDiscardStringContext x.drvPath);
       in if d.success then "<drv ${d.value}>" else "<drv error>")
    else if builtins.isAttrs x then (if depth == 0 then "<attrs>" else lib.mapAttrs (_: normalize (depth - 1)) x)
    else if builtins.isList x then (if depth == 0 then "<list>" else map (normalize (depth - 1)) x)
    else if builtins.isFunction x then "<function>"
    else if builtins.isPath x then toString x
    else if builtins.isString x then builtins.unsafeDiscardStringContext x
    else x;

  # Every unit id and every package name in the plan.  (`package-keys` also
  # has the names haskell.nix's own configuration-nix.nix sets options for;
  # for packages that are not in the plan those only hold that configuration,
  # which may not even evaluate for this project.)
  summary = project:
    let c = project.pkg-set.config; in
    lib.genAttrs (builtins.attrNames c.plan-json-by-id ++ builtins.attrNames c.package-ids-by-name)
      (key: normalize 8 (
        # Pre-existing (GHC provided) units have no source to fetch; their
        # (unused) `src` default fails in both modes in a way `tryEval` can
        # not catch.
        if (c.plan-json-by-id.${key}.type or "") == "pre-existing"
          then builtins.removeAttrs c.packages.${key} [ "src" ]
        # A package name that is not also a unit id only holds the
        # definitions made for that name (the plan's packages are keyed by
        # unit id).  Its `allComponent` fails in the module system (in a way
        # `tryEval` can not catch) and is never used.
        else if !(c.plan-json-by-id ? ${key}) && c.packages.${key} != null
          then builtins.removeAttrs c.packages.${key} [ "allComponent" ]
        else c.packages.${key}));

  # Comparing the two modes can not find a mistake in what they share (which
  # definitions a package gets and in what order), so pin some results of
  # the module system (as evaluated before `rawPlanPackages` existed).
  expectations =
    let
      c = raw.pkg-set.config;
      ids = name: c.package-ids-by-name.${name} or [];
      # `xs` appear in `list`, in this order.
      inOrder = xs: list:
        let is = map (x: lib.lists.findFirstIndex (y: y == x) null list) xs;
        in builtins.all (i: i != null) is && is == lib.sort lib.lessThan is;
      forAll = name: f: ids name != [] && builtins.all (id: f c.packages.${id}) (ids name);
    in {
      "aeson flag set by package name" =
        forAll "aeson" (p: p.flags.ordered-keymap == false);
      "extra ghcOptions: by unit id, then the plan's (cabal.project), then by package name" =
        forAll "extra" (p: inOrder [ "-fby-id" "-fno-omit-yields" "-O2" ] p.ghcOptions);
      "cabal-simple configureFlags: the per-package rule's before the module's" =
        forAll "cabal-simple" (p: inOrder [ "--ghc-option=-Wall" "--ghc-option=-Wno-a" ] p.configureFlags);
      "cabal-simple exe ghcOptions: the later module's, the earlier one's, then by unit id" =
        forAll "cabal-simple" (p: inOrder [ "-fc2" "-fc1" "-fc-by-id" ] p.components.exes.cabal-simple.ghcOptions);
      "cabal-simple configureFlags: localPackages', then the per-package rule's" =
        forAll "cabal-simple" (p: inOrder [ "--ghc-option=-Wlocal" "--ghc-option=-Wall" ] p.configureFlags);
      "random configureFlags: from a module reading the package's `options`" =
        forAll "random" (p: builtins.elem "--random" p.configureFlags);
      "projectPackages only for the project's packages" =
        forAll "cabal-simple" (p: builtins.elem "-fproject" p.ghcOptions)
        && forAll "extra" (p: !(builtins.elem "-fproject" p.ghcOptions));
    };
  failedExpectations = builtins.attrNames (lib.filterAttrs (_: ok: !ok) expectations);

in lib.recurseIntoAttrs {
  ifdInputs = {
    inherit (raw) plan-nix;
  };

  run = runCommand "raw-plan-packages-test" {
    nativeBuildInputs = [ buildPackages.jq ];
    raw = builtins.toJSON (summary raw);
    viaModules = builtins.toJSON (summary viaModules);
    passAsFile = [ "raw" "viaModules" ];
    failedExpectations = lib.concatMapStrings (e: "  ${e}\n") failedExpectations;
    meta.platforms = lib.platforms.all;
    passthru = { inherit raw viaModules summary expectations; };
  } ''
    if [ -n "$failedExpectations" ]; then
      echo "Unexpected package configs (in both modes):"
      printf "%b" "$failedExpectations"
      exit 1
    fi
    jq -S . $rawPath > raw.json
    jq -S . $viaModulesPath > via-modules.json
    if diff -u via-modules.json raw.json; then
      echo "$(jq length raw.json) packages, configs built from the plan match the module system"
      touch $out
    else
      echo "The package configs built from the plan differ from the module system ones (- module system, + plan)"
      exit 1
    fi
  '';
}

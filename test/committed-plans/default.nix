# Committed plans (the `plans` option).  cabal-simple (aeson and its closure)
# built from its committed plan must have the same derivations, with both
# builders, as when the plan is solved, and a stale plan must be refused.
{ stdenv, lib, project', haskellLib, testSrc, compiler-nix-name, evalPackages, evalSystem
, testCabalProjectLocal, testInputMap, runCommand, writeTextDir }:

let
  project = project' {
    inherit compiler-nix-name evalSystem;
    src = testSrc "cabal-simple";
    inputMap = testInputMap;
    cabalProjectLocal = testCabalProjectLocal
      + lib.optionalString (haskellLib.isCrossHost && stdenv.hostPlatform.isAarch64) ''
        constraints: text -simdutf, text source
    '';
    modules = [ { packages.cabal-simple.doHaddock = false; } ];
  };

  # The v2 builder plans with the stable-haskell cabal fork, which hashes
  # UnitIds differently: a project's plan is for one builder.
  projectV2 = project.appendModule { builderVersion = 2; };

  # The `plans` directory as `project.plans.update` writes it.
  plansDir = p: runCommand "committed-plans" {} ''
    mkdir $out
    cp ${p.plans.json} $out/${p.plans.fileName}
  '';
  committed = project.appendModule { plans = plansDir project; };
  committedV2 = projectV2.appendModule { plans = plansDir projectV2; };

  # The same plan, recorded as solved from other planning inputs.
  stalePlan =
    let p = builtins.fromJSON (builtins.readFile project.plans.json);
    in p // { haskell-nix = p.haskell-nix // {
         fingerprint = p.haskell-nix.fingerprint // { project = "stale"; }; }; };
  stale = project.appendModule {
    plans = writeTextDir project.plans.fileName (builtins.toJSON stalePlan);
  };

  # The plan as another eval system writes it: haskell.nix's own `file:`
  # repositories (e.g. the patched hsc2hs one) are other store paths there.
  foreignPlan =
    let
      p = builtins.fromJSON (builtins.readFile project.plans.json);
      fake = uri: lib.concatStrings (map (x: if builtins.isList x then "${builtins.storeDir}/${lib.fixedWidthString 32 "0" ""}-" else x)
        (builtins.split "${builtins.storeDir}/[a-z0-9]{32}-" uri));
    in p // { install-plan = map (u:
         if u ? pkg-src.repo.uri
           then u // { pkg-src = u.pkg-src // { repo = u.pkg-src.repo // { uri = fake u.pkg-src.repo.uri; }; }; }
           else u) p.install-plan; };
  foreign = project.appendModule {
    plans = writeTextDir project.plans.fileName (builtins.toJSON foreignPlan);
  };

  # The v1 plan, used for the v2 builder.
  wrongBuilder = projectV2.appendModule { plans = plansDir project; };

  exe = p: p.hsPkgs.cabal-simple.components.exes.cabal-simple;
  same = name: a: b:
    lib.optional (a.drvPath != b.drvPath) "${name}: ${a.drvPath} (solved) != ${b.drvPath} (committed)";
  refused = name: p:
    lib.optional (builtins.tryEval (exe p).drvPath).success "${name} committed plan was accepted";
  failures =
       same "v1" (exe project) (exe committed)
    ++ same "v2" (exe projectV2) (exe committedV2)
    ++ same "another store's" (exe project) (exe foreign)
    # hsc2hs is the unit whose source the patched hsc2hs repository holds.
    ++ lib.optionals (project.hsPkgs ? hsc2hs) (same "another store's hsc2hs"
         project.hsPkgs.hsc2hs.components.exes.hsc2hs foreign.hsPkgs.hsc2hs.components.exes.hsc2hs)
    ++ refused "a stale" stale
    # (A stable-haskell project is v2 already.)
    ++ lib.optionals (project.args.builderVersion != 2) (refused "the v1 builder's" wrongBuilder);

in lib.recurseIntoAttrs {
  ifdInputs = {
    inherit (project) plan-nix;
  };

  run = runCommand "committed-plans-test" {
    passthru = { inherit project committed committedV2; };
    meta = rec {
      platforms = lib.platforms.all;
      broken = stdenv.hostPlatform.isGhcjs;
      disabled = broken;
    };
  } (if failures == [] then ''
      # Built from the committed plan, by both builders.
      echo ${exe committed} ${exe committedV2}
      touch $out
    '' else ''
      echo ${lib.escapeShellArg (lib.concatStringsSep "\n" failures)} >&2
      exit 1
    '');
}

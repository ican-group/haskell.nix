# Committed plans (the `plans` option).  cabal-simple (aeson and its closure)
# built from its committed plan must have the same derivations, with both
# builders, as when the plan is solved; a stale plan must be refused; and a
# wrong plan with the right fingerprint must fail the build-time plan check.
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
  # UnitIds differently: its plan is a file of its own.
  projectV2 = project.appendModule { builderVersion = 2; };

  # The `plans` directory as `project.plans.update` writes it, holding the
  # plans for both builders (the same file for a stable-haskell compiler,
  # which is always v2).
  plansDir = runCommand "committed-plans" {} ''
    mkdir $out
    cat ${project.plans.json} > $out/${project.plans.fileName}
    cat ${projectV2.plans.json} > $out/${projectV2.plans.fileName}
  '';
  committed = project.appendModule { plans = plansDir; };
  committedV2 = projectV2.appendModule { plans = plansDir; };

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
  wrongBuilder = projectV2.appendModule {
    plans = writeTextDir projectV2.plans.fileName (builtins.readFile project.plans.json);
  };

  # A wrong plan with the right fingerprint: one Hackage package's first
  # flag flipped (its Cabal2Nix entry moved to the matching key, so the plan
  # loads).  Evaluation cannot tell; the plan check that building an exposed
  # component runs must fail.
  wrongPlan =
    let
      p = builtins.fromJSON (builtins.readFile project.plans.json);
      target = lib.findFirst (u: u.type == "configured" && u.style or "" != "local" && (u.flags or {}) != {})
        null p.install-plan;
      flip = fl: let n = builtins.head (builtins.attrNames fl); in fl // { ${n} = !fl.${n}; };
      h = fl: builtins.substring 0 8 (builtins.hashString "sha256" (builtins.toJSON fl));
      suffix = "${target.pkg-name}-${target.pkg-version}-${h target.flags}";
      moved = lib.listToAttrs (lib.concatMap (k: lib.optional (lib.hasSuffix suffix k) {
          name = lib.removeSuffix (h target.flags) k + h (flip target.flags);
          value = p.haskell-nix.packages.${k};
        }) (builtins.attrNames p.haskell-nix.packages));
    in if target == null then null else p // {
      install-plan = map (u:
        if u.pkg-name or "" == target.pkg-name && (u.flags or {}) == target.flags
          then u // { flags = flip u.flags; } else u) p.install-plan;
      haskell-nix = p.haskell-nix // { packages = p.haskell-nix.packages // moved; };
    };
  wrong = project.appendModule {
    plans = writeTextDir project.plans.fileName (builtins.toJSON wrongPlan);
  };
  wrongCheckFailure = evalPackages.testers.testBuildFailure wrong.plans.check;

  exe = p: p.hsPkgs.cabal-simple.components.exes.cabal-simple;
  same = name: a: b:
    lib.optional (a.drvPath != b.drvPath) "${name}: ${a.drvPath} (solved) != ${b.drvPath} (committed)";
  refused = name: p:
    lib.optional (builtins.tryEval (exe p).drvPath).success "${name} committed plan was accepted";
  # The real derivation under an exposed component's plan-check wrapper.
  real = c: c.withoutPlanCheck;
  failures =
       same "v1" (exe project) (real (exe committed))
    ++ same "v2" (exe projectV2) (real (exe committedV2))
    ++ same "another store's" (exe project) (real (exe foreign))
    # hsc2hs is the unit whose source the patched hsc2hs repository holds.
    ++ lib.optionals (project.hsPkgs ? hsc2hs) (same "another store's hsc2hs"
         project.hsPkgs.hsc2hs.components.exes.hsc2hs (real foreign.hsPkgs.hsc2hs.components.exes.hsc2hs))
    # The wrapper is not the real derivation, and nothing internal uses it:
    # the exe's library dependency is the real one too.
    ++ lib.optional ((exe committed).drvPath == (real (exe committed)).drvPath) "the exposed exe has no plan check"
    ++ same "the library" project.hsPkgs.cabal-simple.components.library
         (real committed.hsPkgs.cabal-simple.components.library)
    ++ lib.optionals (wrongPlan != null) (
         lib.optional (!(builtins.tryEval (exe wrong).drvPath).success) "a wrong plan with the right fingerprint did not evaluate")
    ++ refused "a stale" stale
    # (A stable-haskell project is v2 already.)
    ++ lib.optionals (project.args.builderVersion != 2) (refused "the v1 builder's" wrongBuilder);

in lib.recurseIntoAttrs {
  ifdInputs = {
    inherit (project) plan-nix;
  };

  run = runCommand "committed-plans-test" {
    passthru = { inherit project committed committedV2 wrong; };
    meta = rec {
      platforms = lib.platforms.all;
      broken = stdenv.hostPlatform.isGhcjs;
      disabled = broken;
    };
  } (if failures == [] then ''
      # Built from the committed plan, by both builders (and so with the
      # plan check passing).
      echo ${exe committed} ${exe committedV2}
    '' + lib.optionalString (wrongPlan != null) ''
      # The plan check refuses the wrong plan, saying what differs.
      grep -q 'is not the plan cabal solves' ${wrongCheckFailure}/testBuildFailure.log
      grep -qE '^[-+] +"' ${wrongCheckFailure}/testBuildFailure.log
    '' + ''
      touch $out
    '' else ''
      echo ${lib.escapeShellArg (lib.concatStringsSep "\n" failures)} >&2
      exit 1
    '');
}

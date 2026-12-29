# Committed plans (the `plans` option).  cabal-simple (aeson and its closure)
# built from its committed plan must have the same derivations, with both
# builders, as when the plan is solved; a stale plan must be refused; and a
# wrong plan with the right fingerprint must fail the build-time plan check.
# Also a hackage tool's committed and shipped plans, `plansStale`, and what
# the builders take from the plan (system libraries, a Hackage revision of a
# `.cabal` file, hpack, also with a filtered out `.cabal` file or a source
# that must be built to be read), a plan whose index-state is newer than
# haskell.nix's, and the plan's index-state with a project's `index-state:`
# for another repository.
{ stdenv, lib, buildPackages, project', haskellLib, testSrc, compiler-nix-name, evalPackages, evalSystem
, testCabalProjectLocal, testInputMap, runCommand, writeTextDir, haskell-nix }:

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
  # The same plan, recorded as using another nixpkgs' pkg-config module.
  otherPkgconfigPlan =
    let p = builtins.fromJSON (builtins.readFile project.plans.json);
    in p // { haskell-nix = p.haskell-nix // {
         fingerprint = p.haskell-nix.fingerprint // { pkgconfig = { zlib = "0.0"; }; }; }; };
  otherPkgconfig = project.appendModule {
    plans = writeTextDir project.plans.fileName (builtins.toJSON otherPkgconfigPlan);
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
  # flag flipped.  Evaluation cannot tell; the plan check that building an
  # exposed component runs must fail.
  wrongPlan =
    let
      p = builtins.fromJSON (builtins.readFile project.plans.json);
      target = lib.findFirst (u: u.type == "configured" && u.style or "" != "local" && (u.flags or {}) != {})
        null p.install-plan;
      flip = fl: let n = builtins.head (builtins.attrNames fl); in fl // { ${n} = !fl.${n}; };
    in if target == null then null else p // {
      install-plan = map (u:
        if u.pkg-name or "" == target.pkg-name && (u.flags or {}) == target.flags
          then u // { flags = flip u.flags; } else u) p.install-plan;
    };
  wrong = project.appendModule {
    plans = writeTextDir project.plans.fileName (builtins.toJSON wrongPlan);
  };
  wrongCheckFailure = evalPackages.testers.testBuildFailure wrong.plans.check;

  # A stale plan with `plansStale = "solve"`: warns and solves.
  staleSolve = stale.appendModule { plansStale = "solve"; };

  # A hackage tool (`tool'`), with its own `plans` and with plans shipped
  # the way haskell.nix ships them (`shippedPlans`, keyed by the planning
  # inputs' hash), fresh and stale.
  tool = extra: haskell-nix.tool' evalSystem compiler-nix-name "hello" ({
    version = "1.0.0.2";
    cabalProjectLocal = testCabalProjectLocal;
    inputMap = testInputMap;
  } // extra);
  # Solved: not the plan haskell.nix may ship for this tool.
  helloTool = tool { shippedPlans = null; };
  toolPlans = writeTextDir helloTool.project.plans.fileName (builtins.readFile helloTool.project.plans.json);
  helloCommitted = tool { plans = toolPlans; };
  shippedDir = plan: runCommand "shipped-plans" {} ''
    mkdir -p $out/$(dirname ${helloTool.project.plans.shippedFile})
    cat ${plan} > $out/${helloTool.project.plans.shippedFile}
  '';
  helloShipped = tool { shippedPlans = shippedDir helloTool.project.plans.json; };
  staleToolPlan =
    let p = builtins.fromJSON (builtins.readFile helloTool.project.plans.json);
    in p // { haskell-nix = p.haskell-nix // {
         fingerprint = p.haskell-nix.fingerprint // { project = "stale"; }; }; };
  helloShippedStale = tool { shippedPlans = shippedDir (builtins.toFile "stale-plan.json" (builtins.toJSON staleToolPlan)); };
  # Shipped plans for two nixpkgs: the one recording this nixpkgs'
  # pkg-config versions is used, whatever its subdirectory's name.
  otherPkgconfigToolPlan =
    let p = builtins.fromJSON (builtins.readFile helloTool.project.plans.json);
    in p // { haskell-nix = p.haskell-nix // {
         fingerprint = p.haskell-nix.fingerprint // { pkgconfig = { zlib = "0.0"; }; }; }; };
  helloShippedTwo = tool { shippedPlans = runCommand "shipped-plans" {} ''
    dir=$out/$(dirname ${helloTool.project.plans.shippedFile})
    mkdir -p $dir/pkgconfig-0 $dir/pkgconfig-1
    cp ${builtins.toFile "other-plan.json" (builtins.toJSON otherPkgconfigToolPlan)} $dir/pkgconfig-0/${helloTool.project.plans.fileName}
    cp ${helloTool.project.plans.json} $dir/pkgconfig-1/${helloTool.project.plans.fileName}
  ''; };
  isCommittedPlanNix = p: lib.hasSuffix "-committed-plan" p.plan-nix.name;

  committedPlanLib = import ../../lib/committed-plan.nix { inherit lib; };

  # A project that pins its own `index-state:` (a month back), with its
  # committed plan written before a Hackage update: the plan records the
  # newest index-state haskell.nix had then (here the one before the last).
  # The pin must still win, so the plan check solves the same plan.
  indexStates = builtins.attrNames (import evalPackages.haskell-nix.indexStateHashesPath);
  pinnedState = builtins.elemAt indexStates (builtins.length indexStates - 31);
  pinned = project.appendModule {
    cabalProjectLocal = lib.mkForce (project.args.cabalProjectLocal + "\nindex-state: hackage.haskell.org ${pinnedState}\n");
  };
  pinnedBeforeUpdate =
    let p = builtins.fromJSON (builtins.readFile pinned.plans.json);
    in pinned.appendModule {
      plans = writeTextDir pinned.plans.fileName (builtins.toJSON (p // {
        haskell-nix = p.haskell-nix // {
          index-state = builtins.elemAt indexStates (builtins.length indexStates - 2);
        };
      }));
    };

  # A project that sets an `index-state` only for another repository (the
  # patched hsc2hs one, whose entries suit any time): the committed plan's
  # Hackage index-state must still apply, so the plan check solves the plan
  # solved with Hackage pinned to it.  (As a line of the project text it was
  # replaced by the project's own `index-state:`.)  A year back, so that the
  # plan differs from today's (with ghc9124 at least), but a month back for
  # a stable-haskell cross compiler (musl64 too, which `isCrossHost` does
  # not count): its plans take the boot packages from
  # Hackage at the compiler's versions (process 1.6.29.0, from May 2026),
  # which a year back does not have.
  yearBackState = builtins.elemAt indexStates (builtins.length indexStates
    - (if stdenv.hostPlatform != stdenv.buildPlatform
          && buildPackages.haskell-nix.compiler.${compiler-nix-name}.isStableHaskell or false
        then 31 else 366));
  otherRepo = project.appendModule {
    cabalProjectLocal = lib.mkForce (project.args.cabalProjectLocal
      + "\nindex-state: haskell-nix-hsc2hs 2050-01-01T00:00:00Z\n");
  };
  # Both repositories' states in one field (as a later field replaces an
  # earlier one).
  otherRepoPinned = project.appendModule {
    cabalProjectLocal = lib.mkForce (project.args.cabalProjectLocal
      + "\nindex-state: hackage.haskell.org ${yearBackState}, haskell-nix-hsc2hs 2050-01-01T00:00:00Z\n");
  };
  otherRepoCommitted =
    let p = builtins.fromJSON (builtins.readFile otherRepoPinned.plans.json);
        o = builtins.fromJSON (builtins.readFile otherRepo.plans.json);
    in otherRepo.appendModule {
      plans = writeTextDir otherRepo.plans.fileName (builtins.toJSON (p // {
        haskell-nix = p.haskell-nix // {
          index-state = yearBackState;
          fingerprint = p.haskell-nix.fingerprint // { inherit (o.haskell-nix.fingerprint) project; };
        };
      }));
    };

  # `update`'s default directory: a `plans` directory inside a source (as a
  # flake's `./ci/plans` is) is written at that path in the source.
  nestedSource = runCommand "source" {} ''
    mkdir -p $out/ci/plans
    cat ${project.plans.json} > $out/ci/plans/${project.plans.fileName}
  '';
  nested = project.appendModule { plans = "${nestedSource}/ci/plans"; };

  # A project's planning inputs outside its project text.
  imports = dir: project' {
    inherit compiler-nix-name evalSystem;
    src = haskellLib.cleanSourceWith { src = dir; name = "imports"; };
  };
  # The same project with another imported file, and the first one's plan.
  importsChanged = (imports ./imports-b).appendModule {
    plans = writeTextDir (imports ./imports-a).plans.fileName
      (builtins.readFile (imports ./imports-a).plans.json);
  };
  rewritten = committed.appendModule { cabalProjectRewrite = t: t + "\n-- rewritten\n"; };
  withSha256map = committed.appendModule {
    sha256map = { "https://example.com/repo.git" = { "0000000000000000000000000000000000000000" = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="; }; };
  };

  # What the builders get from the plan alone.  A system library added to
  # one library's plan entry (a plan only the plan check would refuse) shows
  # up in that component's `libs`.
  planOf = p: builtins.fromJSON (builtins.readFile p.plans.json);
  libUnit = lib.findFirst (u: u.type == "configured" && u.style or "" != "local" && u.component-name or "" == "lib")
    null (planOf project).install-plan;
  withLibPlan = let p = planOf project; in p // {
    install-plan = map (u: if u.id or "" == libUnit.id
      then u // { extra-libraries = (u.extra-libraries or []) ++ [ "z" ]; } else u) p.install-plan;
  };
  withLib = project.appendModule {
    plans = writeTextDir project.plans.fileName (builtins.toJSON withLibPlan);
  };
  # The package options of a plan unit.
  unitConfig = p: u: p.pkg-set.config.packages.${u.id};
  libsOf = p: (unitConfig p libUnit).components.library.libs;
  # A revised Hackage `.cabal` file is a file the builders fetch, by the
  # plan's hash of it.
  revisedUnit = lib.findFirst (u: u ? pkg-cabal-revision) null (planOf project).install-plan;
  revisedCabal = p: (unitConfig p revisedUnit).package-description-override;
  # A local package with only a `package.yaml`: the builders run hpack.
  hpackProject = project' {
    inherit compiler-nix-name evalSystem;
    src = testSrc "cabal-hpack";
    supportHpack = true;
    modules = [ { packages.cabal-hpack.doHaddock = false; } ];
  };
  hpackCommitted = hpackProject.appendModule {
    plans = writeTextDir hpackProject.plans.fileName (builtins.readFile hpackProject.plans.json);
  };
  hpackUnit = lib.findFirst (u: u.pkg-name or "" == "cabal-hpack") null (planOf hpackProject).install-plan;
  cabalGenerator = p: (unitConfig p hpackUnit).cabal-generator;
  # A `package.yaml` with a stale, generated `.cabal` file beside it, which
  # the source filter drops (as `cleanGit` drops a gitignored one): plan-nix
  # runs hpack on it, so the builders must too, and the fingerprint is the
  # `package.yaml`'s.  With the project's own `hpack`, the builders get the
  # `.cabal` file it generated as text (a file in `hpackOutputs` would
  # change with every file of the project).
  hpackStale = project' {
    inherit compiler-nix-name evalSystem;
    src = haskellLib.cleanSourceWith {
      src = ./hpack-stale;
      name = "hpack-stale";
      filter = path: _type: !(lib.hasSuffix ".cabal" path);
    };
    supportHpack = true;
  };
  hpackStaleCommitted = hpackStale.appendModule {
    plans = writeTextDir hpackStale.plans.fileName (builtins.readFile hpackStale.plans.json);
  };
  hpackStaleOwn = hpackStale.appendModule { hpack = evalPackages.haskell-nix.nix-tools-unchecked; };
  hpackStaleUnit = lib.findFirst (u: u.pkg-name or "" == "hpack-stale") null (planOf hpackStale).install-plan;
  hpackStaleExe = p: p.hsPkgs.hpack-stale.components.exes.hpack-stale;
  hpackStaleOverride = p: (unitConfig p hpackStaleUnit).package-description-override;

  # The same package from a source that must be built to be read (as
  # fetchFromGitHub's is), with a committed plan and the project text given:
  # nothing reads the source at eval time.  With a source that cannot be
  # built, evaluation would fail.  The plan check (a build) solves it from
  # the unfiltered source.
  hpackFetched = src: project' {
    inherit compiler-nix-name evalSystem src;
    supportHpack = true;
    projectFileName = "cabal.project";
    cabalProject = "packages: .\n";
  };
  fetchedSrc = runCommand "hpack-fetched-src" {} ''
    cp -r ${./hpack-stale} $out
    chmod -R +w $out
    rm $out/*.cabal
  '';
  hpackFetchedSolved = hpackFetched fetchedSrc;
  hpackFetchedPlans = writeTextDir hpackFetchedSolved.plans.fileName (builtins.readFile hpackFetchedSolved.plans.json);
  hpackFetchedCommitted = hpackFetchedSolved.appendModule { plans = hpackFetchedPlans; };
  hpackUnbuildable = (hpackFetched (runCommand "unbuildable-src" {} "exit 1")).appendModule { plans = hpackFetchedPlans; };

  # A plan from a newer haskell.nix, whose index-state this one has no index
  # for: stale (solved with `plansStale = "solve"`, and when shipped).
  futureState = "2999-01-01T00:00:00Z";
  withFutureState = p: p // { haskell-nix = p.haskell-nix // { index-state = futureState; }; };
  future = project.appendModule {
    plans = writeTextDir project.plans.fileName (builtins.toJSON (withFutureState (planOf project)));
  };
  futureSolve = future.appendModule { plansStale = "solve"; };
  helloShippedFuture = tool { shippedPlans = shippedDir (builtins.toFile "future-plan.json"
    (builtins.toJSON (withFutureState (builtins.fromJSON (builtins.readFile helloTool.project.plans.json))))); };

  # A revised `.cabal` file from a repository index (as one from a
  # repository other than Hackage is): under the name of the one fetched
  # from Hackage it is the same store path, and under another name (so that
  # it is really extracted) the same file.
  fromIndex = name: haskellLib.cabalFileFromIndex {
    inherit name;
    inherit (revisedUnit) pkg-name pkg-version;
    sha256 = revisedUnit.pkg-cabal-sha256;
    indexes = [ "${project.dotCabalDir}/packages/hackage.haskell.org" ];
  };

  # Repository URIs in a committed plan, against this project text.
  fakePath = c: n: "${builtins.storeDir}/${lib.fixedWidthString 32 c ""}-${n}";
  renameRepos = committedPlanLib.mkRenameStorePaths {
    texts = [ "url: file:${fakePath "a" "source"}\nurl: file:${fakePath "b" "source"}\nurl: file:${fakePath "c" "repo"}\n" ];
  };

  exe = p: p.hsPkgs.cabal-simple.components.exes.cabal-simple;
  same = name: a: b:
    lib.optional (a.drvPath != b.drvPath) "${name}: ${a.drvPath} (solved) != ${b.drvPath} (committed)";
  refused = name: p:
    lib.optional (builtins.tryEval (builtins.head (builtins.attrValues
      (haskellLib.selectProjectPackages p.hsPkgs))).components.exes).success "${name} committed plan was accepted";
  # The real derivation under an exposed component's plan-check wrapper.
  real = c: c.withoutPlanCheck or c;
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
    # A cross plan's UnitIds depend on the build platform, so it is in the name.
    ++ lib.optional (!lib.hasSuffix "-from-${stdenv.buildPlatform.config}.json" project.projectCross.musl64.plans.fileName)
         "a cross plan file name has no build platform: ${project.projectCross.musl64.plans.fileName}"
    # A cabal.project `index-state:` wins over the committed plan's.
    ++ same "pinned index-state" pinned.hsPkgs.cabal-simple.components.exes.cabal-simple
         (real pinnedBeforeUpdate.hsPkgs.cabal-simple.components.exes.cabal-simple)
    # The committed Hackage index-state with an `index-state:` for another
    # repository only.
    ++ same "another repository's index-state" otherRepoPinned.hsPkgs.cabal-simple.components.exes.cabal-simple
         (real otherRepoCommitted.hsPkgs.cabal-simple.components.exes.cabal-simple)
    ++ lib.optional (project.plans.defaultDir != "nix/plans") "default plans directory: ${toString project.plans.defaultDir}"
    ++ lib.optional (committed.plans.defaultDir != null) "a store path plans directory gave a default: ${toString committed.plans.defaultDir}"
    ++ lib.optional (nested.plans.defaultDir != "ci/plans") "plans directory in a source: ${toString nested.plans.defaultDir}"
    ++ same "plans in a source" (exe project) (real (exe nested))
    ++ refused "a changed imported file's" importsChanged
    ++ refused "a changed cabalProjectRewrite's" rewritten
    ++ refused "a changed sha256map's" withSha256map
    ++ lib.optional (libUnit != null && builtins.length (libsOf withLib) != builtins.length (libsOf project) + 1)
         "a system library in the plan is not in ${libUnit.pkg-name}'s libs"
    ++ lib.optionals (revisedUnit != null) (
         lib.optional (!(lib.isDerivation (revisedCabal project)
             && lib.hasSuffix "-r${revisedUnit.pkg-cabal-revision}.cabal" (revisedCabal project).name))
           "${revisedUnit.pkg-name}'s revised .cabal file is not fetched: ${builtins.toJSON (revisedCabal project)}"
         ++ lib.optional ((revisedCabal committed).drvPath or null != (revisedCabal project).drvPath)
           "${revisedUnit.pkg-name}'s revised .cabal file differs with the committed plan")
    ++ lib.optional ((unitConfig hpackStale hpackStaleUnit).cabal-generator != "hpack")
         "a package.yaml package with a filtered out .cabal file has no cabal-generator"
    ++ lib.optional ((unitConfig hpackStaleCommitted hpackStaleUnit).cabal-generator != "hpack")
         "a package.yaml package with a filtered out .cabal file has no cabal-generator with a committed plan"
    ++ lib.optional ((planOf hpackStale).haskell-nix.fingerprint.packages != { "package.yaml" = builtins.hashFile "sha256" ./hpack-stale/package.yaml; })
         "the fingerprint of a package.yaml package with a filtered out .cabal file: ${builtins.toJSON (planOf hpackStale).haskell-nix.fingerprint.packages}"
    ++ same "a package.yaml package with a filtered out .cabal file" (hpackStaleExe hpackStale) (real (hpackStaleExe hpackStaleCommitted))
    ++ lib.optional (!(builtins.isString (hpackStaleOverride hpackStaleOwn) && !lib.hasPrefix builtins.storeDir (hpackStaleOverride hpackStaleOwn)))
         "the .cabal file the project's hpack generated is not text: ${builtins.toJSON (hpackStaleOverride hpackStaleOwn)}"
    ++ same "a package.yaml package from a fetched source" (hpackStaleExe hpackFetchedSolved) (real (hpackStaleExe hpackFetchedCommitted))
    ++ lib.optional ((unitConfig hpackUnbuildable hpackStaleUnit).cabal-generator != "hpack")
         "a package.yaml package from an unread source has no cabal-generator with a committed plan"
    ++ lib.optional (!lib.hasPrefix builtins.storeDir (hpackStaleExe hpackUnbuildable).drvPath)
         "a package.yaml package from an unread source did not evaluate"
    ++ refused "an index-state too new" future
    ++ same "an index-state too new with plansStale = \"solve\"" (exe project) (exe futureSolve)
    ++ same "a shipped tool plan with an index-state too new" helloTool helloShippedFuture
    ++ lib.optional (revisedUnit != null && (fromIndex (revisedCabal project).name).outPath != (revisedCabal project).outPath)
         "a revised .cabal file from the index is not the one fetched from Hackage"
    ++ lib.optional (cabalGenerator hpackProject != "hpack") "a package.yaml package has no cabal-generator"
    ++ lib.optional (cabalGenerator hpackCommitted != "hpack") "a package.yaml package has no cabal-generator with a committed plan"
    ++ same "an hpack package" hpackProject.hsPkgs.cabal-hpack.components.exes.cabal-hpack
         (real hpackCommitted.hsPkgs.cabal-hpack.components.exes.cabal-hpack)
    ++ lib.optional (renameRepos "file:${fakePath "b" "source"}" != "file:${fakePath "b" "source"}")
         "a repository path in the project text was renamed"
    ++ lib.optional (renameRepos "file:${fakePath "d" "repo"}" != "file:${fakePath "c" "repo"}")
         "a repository path from another store was not renamed"
    ++ lib.optional (builtins.tryEval (renameRepos "file:${fakePath "d" "source"}")).success
         "an ambiguous repository name was renamed"
    ++ lib.optionals (wrongPlan != null) (
         lib.optional (!(builtins.tryEval (exe wrong).drvPath).success) "a wrong plan with the right fingerprint did not evaluate")
    ++ refused "a stale" stale
    ++ refused "another nixpkgs' pkg-config versions'" otherPkgconfig
    ++ lib.optional ((planOf project).haskell-nix.fingerprint.pkgconfig or null == null)
         "a plan does not record its pkg-config versions"
    ++ same "a stale plan with plansStale = \"solve\"" (exe project) (exe staleSolve)
    ++ lib.optional (staleSolve.plan-nix.drvPath != project.plan-nix.drvPath) "a stale plan with plansStale = \"solve\" did not solve"
    # `plan-nix` with a committed plan is that plan, not a solve.
    ++ lib.optional (!isCommittedPlanNix committed) "plan-nix with a committed plan is a solve"
    ++ same "a tool's" helloTool (real helloCommitted)
    ++ same "a shipped tool plan" helloTool helloShipped
    ++ lib.optional (!isCommittedPlanNix helloShipped.project) "a shipped tool plan was not used"
    ++ same "a shipped tool plan for this nixpkgs' pkg-config versions" helloTool helloShippedTwo
    ++ lib.optional (!isCommittedPlanNix helloShippedTwo.project) "a shipped tool plan for this nixpkgs' pkg-config versions was not used"
    ++ same "a stale shipped tool plan" helloTool helloShippedStale
    ++ lib.optional (helloShippedStale.project.plan-nix.drvPath != helloTool.project.plan-nix.drvPath) "a stale shipped tool plan was not solved"
    # (A stable-haskell project is v2 already.)
    ++ lib.optionals (project.args.builderVersion != 2) (refused "the v1 builder's" wrongBuilder);

in lib.recurseIntoAttrs {
  ifdInputs = {
    inherit (project) plan-nix;
  };

  run = runCommand "committed-plans-test" {
    passthru = { inherit project committed committedV2 wrong pinnedBeforeUpdate otherRepoCommitted otherRepoPinned otherRepo; };
    meta = rec {
      platforms = lib.platforms.all;
      broken = stdenv.hostPlatform.isGhcjs;
      disabled = broken;
    };
  } (if failures == [] then ''
      # Built from the committed plan, by both builders (and so with the
      # plan check passing).
      echo ${exe committed} ${exe committedV2} ${helloCommitted}
      # The pinned project's plan check passes after the Hackage update.
      echo ${pinnedBeforeUpdate.plans.check}
      # And the plan check with another repository's index-state.
      echo ${otherRepoCommitted.plans.check}
      # hpack ran for the package whose .cabal file was filtered out.
      echo ${hpackStaleExe hpackStale} ${hpackStaleExe hpackStaleOwn}
      # The plan check of the fetched source's committed plan passes.
      echo ${hpackStaleExe hpackFetchedCommitted}
    '' + lib.optionalString (revisedUnit != null) ''
      cmp ${fromIndex "from-index.cabal"} ${revisedCabal project}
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

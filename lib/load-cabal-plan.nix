{haskellLib, pkgs}:
{ callProjectResults, selectedCompiler
, # A committed plan (`plans` project option): the planner's plan.json with a
  # top-level `haskell-nix` object (its fingerprint, index-state and
  # platforms).  When given, nothing here reads the plan-nix output, so no
  # plan is solved.  Either way, everything here comes from the plan.
  committedPlan ? null
, # The hash of the project's planning inputs, compared with the one stored
  # in `committedPlan` (and stored by `extendedPlan`).
  planInputsHash ? null
, # Read a solved plan's package information from the Cabal2Nix files
  # (the `legacyPlanReader` project option).
  legacyPlanReader ? false
, # The update command to name when a committed plan is stale.
  updateHint ? ""
, # Maps the store paths in a committed plan's repository URIs to this
  # evaluation's (see overlays/haskell.nix).
  renameStorePaths ? (s: s)
, # Why the committed plan is stale, found by the caller (see
  # overlays/haskell.nix).
  extraStaleReasons ? []
, # The version the planner sees of each pkg-config module (the eval
  # packages' `pkgconfigModuleVersions`, see overlays/cabal-pkg-config.nix).
  pkgconfigVersions ? null
, # Packages the plan has from `source-repository-package`s that are the
  # compiler's (`stableHaskellForkedBootPackageNames`): not local.
  forkedBootPackageNames ? []
}:
let
  # Read the plan.json file `plan-nix` derivation, or the committed plan
  # without its `haskell-nix` object (so that the plan the modules see, and
  # everything the builders derive from it, is the same either way).
  plan-json-raw =
    if committedPlan != null
      then builtins.seq staleCheck (
        let plan = builtins.removeAttrs committedPlan [ "haskell-nix" ]; in
        plan // {
          install-plan = map (p:
            if p ? pkg-src.repo.uri
              then p // { pkg-src = p.pkg-src // { repo = p.pkg-src.repo // {
                uri = renameStorePaths p.pkg-src.repo.uri; }; }; }
              else p) plan.install-plan;
        })
      else builtins.fromJSON (
        builtins.unsafeDiscardStringContext (
          builtins.readFile (callProjectResults.projectNix + "/plan.json")));
  # Build-machine twins under their own ids.
  #
  # The fork stage-qualifies every goal, but make-install-plan emits bare
  # (unqualified) ids, so a package needed on BOTH machines appears twice
  # under ONE id: a host unit and a build-machine unit (local packages'
  # unhashed `pkga-0.1.0.0-inplace-pkga-exe`; on these plans hackage
  # packages' `-inplace` ids too).  Everything downstream keys by id, so
  # one twin used to be dropped -- the build one -- and a build tool's slice
  # could only be found outside this plan (`hsPkgs.pkgsBuildBuild`, another
  # plan.json), and a build-machine unit's deps resolved to HOST twins.
  #
  # Key each colliding build twin as `<id>:build` instead, and point every
  # build-machine reference at it: a build unit's `depends`, every unit's
  # `exe-depends` (build tools run on the build machine) and every `setup`
  # component's `depends` (setup scripts do too).  Host references are
  # unchanged.  Each twin then has its own package entry, its own slice and
  # its own plan entry, so nothing about it comes from outside its closure.
  # (`:` cannot occur in a cabal unit id, so the key cannot collide.)  A
  # no-op for plans without two machines.
  plan-json = plan-json-raw // {
    install-plan =
      let
        stageOf = haskellLib.planUnitStage;
        isConfigured = p: p.type == "configured";
        hostIds = pkgs.lib.listToAttrs (pkgs.lib.concatMap
          (p: pkgs.lib.optional (isConfigured p && stageOf p == "host")
                { name = p.id; value = null; })
          plan-json-raw.install-plan);
        # Configured OR pre-existing: in a two-stage plan the build
        # machine's installed boot libs are pre-existing units, and the
        # ones registered without an `-inplace` suffix (`rts-1.0.3`,
        # `ghc-internal-9.1400.0`, ...) share their id with the host's
        # from-source unit.
        isBuildTwin = p:
          (isConfigured p || p.type == "pre-existing")
          && stageOf p == "build" && hostIds ? ${p.id};
        twinIds = pkgs.lib.listToAttrs (pkgs.lib.concatMap
          (p: pkgs.lib.optional (isBuildTwin p) { name = p.id; value = null; })
          plan-json-raw.install-plan);
        toBuild = id: if twinIds ? ${id} then "${id}:build" else id;
        rewriteComponents = onBuild: pkgs.lib.mapAttrs (n: c:
          c
          // pkgs.lib.optionalAttrs (c ? depends && (onBuild || n == "setup"))
               { depends = map toBuild c.depends; }
          // pkgs.lib.optionalAttrs (c ? exe-depends)
               { exe-depends = map toBuild c.exe-depends; });
        rewrite = p:
          if !(isConfigured p || p.type == "pre-existing") then p
          else let onBuild = stageOf p == "build"; in
            p
            // pkgs.lib.optionalAttrs (isBuildTwin p) { id = "${p.id}:build"; }
            // pkgs.lib.optionalAttrs (p ? depends && onBuild)
                 { depends = map toBuild p.depends; }
            // pkgs.lib.optionalAttrs (p ? exe-depends)
                 { exe-depends = map toBuild p.exe-depends; }
            // pkgs.lib.optionalAttrs (p ? components)
                 { components = rewriteComponents onBuild p.components; };
      in if twinIds == {} then plan-json-raw.install-plan
         else map rewrite plan-json-raw.install-plan;
  };
  # Add context back to strings from `plan.json` that reference store paths.
  # Uses concatenation with a zero-length context string instead of
  # builtins.appendContext (which fails for store paths that don't exist locally).
  addContext = s:
    let storeDirMatch = builtins.match ".*(${builtins.storeDir}/[^/]+).*" s;
    in if storeDirMatch == null
      then s
      else callProjectResults.rawCabalProjectContext + s;
  # A package can legitimately appear TWICE in the install-plan: once as a
  # `pre-existing` unit (reported installed by the compiler / the plan-time
  # dummy `ghc-pkg dump`) and once as a `configured` unit rebuilt from source.
  # This happens with the stable-haskell stage2/cross projects, where boot
  # libraries are both reported installed by the (dummy) boot compiler AND
  # listed as local packages — cabal builds and registers the local one, so it
  # must win.  Otherwise the pre-existing shadow makes `lookupDependency` treat
  # the unit as pre-existing and drop it from `depends`, while the boot
  # compiler's package DB is actually empty — Cabal-8010 "missing or private
  # dependencies".
  #
  # The pre-existing shadow's id relates to the configured id in one of two
  # ways, and both must be recognised:
  #   * SAME id — GHC registers `rts` and `system-cxx-std-lib` without the
  #     `-inplace` suffix, so the dummy dump mirrors that (`rts-1.0.3`).  Here
  #     the deduped plan already keys the configured unit under that id.
  #   * `-inplace` SUFFIX — every other boot lib is dumped as
  #     `base-4.22.0.0-inplace` (GHC ≥ 9.8 registers in-tree boot libs with the
  #     suffix; see the dummy-dump synthesis in call-cabal-project-to-nix.nix)
  #     while the rebuilt local unit registers under the bare `base-4.22.0.0`.
  #     A dependent still `depends` on the `-inplace` id, so we must both drop
  #     the shadow AND redirect that id to the configured sibling.  The
  #     configured boot lib is built with `--ipid=$pkgid-inplace`, so its
  #     `package.conf.d` carries *both* `base-4.22.0.0.conf` and
  #     `base-4.22.0.0-inplace.conf` — resolving the dependent to the
  #     configured derivation therefore satisfies its `--dependency=base=
  #     base-4.22.0.0-inplace` exact-configuration pin.
  #
  # A configured unit with a same-name-version `-inplace` pre-existing sibling
  # only arises when a boot lib is rebuilt at its bundled version under the
  # stable-haskell `-inplace` ipid scheme; ordinary projects never produce that
  # pairing, so this is a no-op for them.
  # Build-machine twins no longer share their host twin's id (see
  # `plan-json` above), so there is nothing to drop here.
  install-plan-staged = plan-json.install-plan;

  configuredById = pkgs.lib.listToAttrs (pkgs.lib.concatMap
    (p: pkgs.lib.optional (p.type == "configured") { name = p.id; value = p; })
    install-plan-staged);
  # Two-stage plans (stable-haskell `-target` cross compilers, whose target
  # global db — and hence the plan-time dump — is EMPTY): every
  # pre-existing unit is a BUILD-stage installed package from the native
  # compiler's db, never a shadow of a host configured unit.  A host boot
  # lib rebuilt from source (`base-4.22.0.0`) and the build-stage installed
  # one (`base-4.22.0.0-inplace`) are BOTH live, for different stages —
  # redirecting the latter to the former would hand build-stage tools a
  # cross-target base.  Skip the dedup entirely.
  isTwoStagePlan = selectedCompiler.emptyGlobalPackageDb or false;
  # The configured id shadowed by a pre-existing unit `p`, or null.
  shadowedConfiguredId = p:
    if isTwoStagePlan then null
    else if p.type != "pre-existing" then null
    else if configuredById ? ${p.id} then p.id
    else let bare = pkgs.lib.removeSuffix "-inplace" p.id;
         in if bare != p.id && configuredById ? ${bare} then bare else null;
  install-plan = builtins.filter (p: shadowedConfiguredId p == null)
    install-plan-staged;

  # All the units in the plan indexed by unit ID.  On top of the deduped plan,
  # redirect each dropped `-inplace` shadow id to its configured sibling so a
  # dependent's `depends` reference resolves to the rebuilt unit.
  by-id = (pkgs.lib.listToAttrs (map (x: { name = x.id; value = x; }) install-plan))
    // (pkgs.lib.listToAttrs (pkgs.lib.concatMap
         (p: let s = shadowedConfiguredId p;
             in pkgs.lib.optional (s != null && s != p.id)
                  { name = p.id; value = configuredById.${s}; })
         plan-json.install-plan));

  # HOST-stage id resolution.  In a two-stage plan (stable-haskell `-target`
  # cross compiler, whose target global db — and hence the plan-time dummy
  # dump — is EMPTY) a pre-existing BUILD-stage boot lib and the configured
  # HOST-stage from-source twin share one bare id (e.g. `base-4.22.0.0`;
  # the dedup above is skipped for two-stage plans).  `by-id` is first-wins
  # over the plan and the pre-existing entry comes first — so a HOST
  # consumer's `depends` edge resolves to the pre-existing stub and
  # `lookupDependency` drops it as compiler-provided, even though the
  # target db is actually empty.  cabal then fails to solve the boot dep
  # ("next goal: host:base … fail (backjumping)").  Prefer the configured
  # twin for host consumers so the from-source boot slice is composed in.
  # A pre-existing unit with NO configured twin (genuinely
  # compiler/system-provided) is left alone, and non-two-stage plans (which
  # dedup the shadow) are byte-identical to `by-id`.
  by-id-host = if !isTwoStagePlan then by-id else by-id // configuredById;

  # Single-pass categorization via builtins.groupBy (runs in C++, O(n log k)).
  # Replaces three separate concatMap+optional filters over the full plan.
  # The buckets match what the previous filter expressions accepted exactly.
  # Anything outside that set (e.g. a future cabal type/style we don't yet
  # recognize) throws rather than being silently dropped or misclassified
  # as a global hackage package -- silent drops were a footgun that hid
  # genuinely unhandled plan shapes.
  partitioned = let
    grouped = builtins.groupBy (p:
      if p.type == "pre-existing" then "preExisting"
      else if p.type == "configured" && p.style == "local" then "local"
      else if p.type == "configured" && (p.style == "global" || p.style == "inplace") then "nonLocal"
      else throw "load-cabal-plan: unexpected install-plan entry ${p.id or "<no id>"}: type=${p.type or "<unset>"} style=${p.style or "<unset>"}"
    ) install-plan;
  in {
    preExisting = grouped.preExisting or [];
    nonLocal = grouped.nonLocal or [];
    local = grouped.local or [];
  };

  # Memoized transitive pre-existing dependency lookup.
  # For each unit ID, stores the set of pre-existing package names
  # reachable through its dependency graph.  Uses Nix lazy evaluation
  # for memoization -- each entry is computed at most once.
  pre-existing-depends =
    (pkgs.lib.listToAttrs (map (p: {
      name = p.id;
      value =
        let
          directDeps = p.depends or p.components.lib.depends;
          selfEntry = pkgs.lib.optionalAttrs (p.type == "pre-existing") { ${p.pkg-name} = null; };
          transitiveDeps = pkgs.lib.listToAttrs (
            map (dname: { name = dname; value = null; })
              (pkgs.lib.concatMap (d: builtins.attrNames pre-existing-depends.${d}) directDeps));
        in selfEntry // transitiveDeps;
    }) install-plan))
    # Redirect each dropped `-inplace` shadow id to its configured sibling's
    # closure so a dependent whose raw `depends` references the `-inplace` id
    # (which no longer keys the deduped plan) still resolves.  The configured
    # unit isn't pre-existing, so the redirect drops the boot lib from the
    # dependent's pre-existing set — it moves into `depends` instead.
    // (pkgs.lib.listToAttrs (pkgs.lib.concatMap
         (p: let s = shadowedConfiguredId p;
             in pkgs.lib.optional (s != null && s != p.id)
                  { name = p.id; value = pre-existing-depends.${s}; })
         plan-json.install-plan));

  # HOST-stage pre-existing closure — the counterpart to `by-id-host`.
  # A boot lib that has a configured from-source twin is NOT
  # compiler-provided for a host consumer, so it must stay out of the
  # consumer's `pre-existing` set (it belongs in `depends`).  Recurse
  # through the host-preferred unit per id so the whole boot closure
  # resolves from source (empty pre-existing sets), while a genuinely
  # pre-existing-only unit keeps its self entry.  Identical to
  # `pre-existing-depends` for non-two-stage plans.
  pre-existing-depends-host =
    if !isTwoStagePlan then pre-existing-depends
    else pkgs.lib.listToAttrs (map (id:
      let p = by-id-host.${id};
          directDeps = p.depends or p.components.lib.depends;
          selfEntry = pkgs.lib.optionalAttrs (p.type == "pre-existing") { ${p.pkg-name} = null; };
          transitiveDeps = pkgs.lib.listToAttrs (
            map (dname: { name = dname; value = null; })
              (pkgs.lib.concatMap (d: builtins.attrNames pre-existing-depends-host.${d}) directDeps));
      in { name = id; value = selfEntry // transitiveDeps; })
      (pkgs.lib.unique (map (p: p.id) install-plan)));

  lookupPreExisting = ped: depends:
    pkgs.lib.concatMap (d: builtins.attrNames ped.${d}) depends;
  # Lookup a dependency in `hsPkgs`, resolving ids through `idMap`
  # (`by-id` for build/setup scope, `by-id-host` for host library/exe
  # scope — see `lookupDependencies`).
  lookupDependency = idMap: let
    lookupDependency' = hsPkgs: d: let
      # `idMap` redirects a dropped `-inplace` shadow id to its configured
      # sibling entry, so index `hsPkgs` by the sibling's real id — indexing by
      # the raw `-inplace` id would auto-vivify an undefined module stub (its
      # plan entry was dropped) and fail on `package.license`.
      resolvedId = idMap.${d}.id;
      instantiated-with = idMap.${d}.instantiated-with or {};
      instantiations = pkgs.lib.mapAttrs (_: value: value // {
        unit = lookupDependency' hsPkgs value.unit-id;
      }) instantiated-with;
      lib-comp' = hsPkgs.${resolvedId} or hsPkgs."${idMap.${d}.pkg-name}-${idMap.${d}.pkg-version}" or hsPkgs.${idMap.${d}.pkg-name};
      lib-comp = if instantiations == {} then lib-comp' else lib-comp' // {
        inherit instantiations;
      };
      sublib-comp' = hsPkgs.${resolvedId}.components.sublibs.${pkgs.lib.removePrefix "lib:" idMap.${d}.component-name};
      sublib-comp = if instantiations == {} then sublib-comp' else sublib-comp'.override { inherit instantiations; };
      comp = if idMap.${d}.component-name or "lib" == "lib"
             then lib-comp
             else sublib-comp;
      in comp;
  in hsPkgs: d:
      pkgs.lib.optional (idMap.${d}.type != "pre-existing") (lookupDependency' hsPkgs d);
  # Lookup an executable dependency.
  #
  # Two-stage plans carry their build tools as BUILD-stage units of the
  # SAME plan (built natively — comp-v2-builder gives stage:"build" units
  # the build compiler), so the exe-depends id resolves right here in
  # `hsPkgs`.  Single-stage cross plans predate that: their tools live in
  # the separate `pkgsBuildBuild` (native) project, found by id or —
  # since that project's plan differs — by name.
  lookupExeDependency = hsPkgs: d:
    if isTwoStagePlan
    then (hsPkgs.${d} or hsPkgs.${by-id.${d}.pkg-name}).components.exes.${pkgs.lib.removePrefix "exe:" by-id.${d}.component-name}
    else (hsPkgs.pkgsBuildBuild.${d} or hsPkgs.pkgsBuildBuild.${by-id.${d}.pkg-name}).components.exes.${pkgs.lib.removePrefix "exe:" by-id.${d}.component-name};
  # Populate `depends`, `pre-existing` and `build-tools`
  #
  # Two-stage plans get NO build-tools entries: their tools are
  # BUILD-stage units the fork elaborates inplace — each consuming
  # slice's cabal builds them itself (into the staged dist store, where
  # composition + unit receipts let later slices reuse them).  A
  # separate haskell.nix slice per tool would re-plan the tool
  # single-stage and compute a different (hashed, BuildAndInstall)
  # unit id that no consumer would ever look up.
  # `hostStage` picks the id-resolution scope: host library/exe deps
  # (`true`) prefer the configured from-source boot twin; setup/build
  # deps (`false`) keep the pre-existing (build-stage, compiler-provided)
  # boot lib.  The two differ only for two-stage cross plans — see
  # `by-id-host` / `pre-existing-depends-host`.
  lookupDependencies = hostStage: hsPkgs: depends: exe-depends: {
    depends = pkgs.lib.concatMap
      (lookupDependency (if hostStage then by-id-host else by-id) hsPkgs) depends;
    pre-existing = lookupPreExisting
      (if hostStage then pre-existing-depends-host else pre-existing-depends) depends;
    build-tools =
      pkgs.lib.optionals (!isTwoStagePlan)
        (map (lookupExeDependency hsPkgs) exe-depends);
  };
  # Build-machine units of a two-stage plan (#2628).  The package set's
  # module args (`system`, `compiler`, `pkgs`, `pkgconfPkgs`) describe the
  # HOST platform, so they would find a build-machine unit's system and
  # pkg-config deps in the target's package set -- while the unit is
  # compiled natively (comp-v2-builder's `isBuildStageUnit`) and cabal
  # solves it (and resolves its conditions) for the build machine.  Swap in
  # the build platform's instead.  Bound once per plan; a no-op for
  # single-stage plans.
  buildMachineArgs =
    let
      buildPkgs = pkgs.pkgsBuildBuild;
      cabalBuild = import ./cabal-system-compiler.nix { inherit (pkgs) lib; } {
        inherit (buildPkgs) stdenv;
        compilerVersion = (selectedCompiler.buildGHC or selectedCompiler).version;
      };
    in {
      inherit (cabalBuild) system compiler;
      pkgs = import ./system-pkgs.nix buildPkgs;
      pkgconfPkgs = import ./pkgconf-nixpkgs-map.nix buildPkgs;
    };
  argsFor = p: args:
    if isTwoStagePlan && haskellLib.planUnitStage p == "build"
      then args // buildMachineArgs
      else args;
  # ── What the planner writes for each unit (nix-tools make-install-plan,
  # `PlanPackageInfo.hs`) in place of a `.cabal` file ──
  #
  # Units of the project's own packages and of `source-repository-package`s:
  # the packages haskell.nix filters to what each component uses
  # (lib/clean-cabal-component.nix) and treats as local in shells.  The
  # planner writes their source fields too.
  isLocalUnit = p: p.type == "configured" && p.style == "local";
  isSourceUnit = p: isLocalUnit p || p.pkg-src.type or "" == "source-repo";
  # The `package` options.
  planPackage = p:
    let files = p.package-files or {}; in {
      specVersion = p.cabal-version;
      inherit (p) license;
      buildType = p.build-type;
      pkgconfNames = p.pkgconfig-names or [];
      setup-depends = []; # The correct setup depends will be in `components.setup.depends`
    } // pkgs.lib.optionalAttrs (isSourceUnit p) {
      isLocal = !(p.pkg-src.type or "" == "source-repo" && builtins.elem p.pkg-name forkedBootPackageNames);
      detailLevel = "FullDetails";
      licenseFiles = files.license-files or [];
      dataDir = files.data-dir or "";
      dataFiles = files.data-files or [];
      extraSrcFiles = files.extra-src-files or [];
      extraTmpFiles = files.extra-tmp-files or [];
      extraDocFiles = files.extra-doc-files or [];
    };
  # The options of a component `c` (its object in the plan): its system
  # libraries, frameworks and pkg-config packages, found as the generated
  # Cabal2Nix expressions used to find them (`pkgs` and `pkgconfPkgs` with
  # `errorHandler` fallbacks), and the source fields of a source unit.
  planComponent = args: p: c:
    let names = k: c.${k} or [];
    in {
      libs = map (n: args.pkgs.${n} or (args.errorHandler.sysDepError n)) (names "extra-libraries");
      frameworks = map (n: args.pkgs.${n} or (args.errorHandler.sysDepError n)) (names "frameworks");
      pkgconfig = map (n: args.pkgconfPkgs.${n} or (args.errorHandler.pkgConfDepError n)) (names "pkgconfig-depends");
    } // pkgs.lib.optionalAttrs (isSourceUnit p) ({
      asmSources = names "asm-sources";
      cmmSources = names "cmm-sources";
      cSources = names "c-sources";
      cxxSources = names "cxx-sources";
      jsSources = names "js-sources";
      includeDirs = names "include-dirs";
      includes = names "includes";
      mainPath = names "main-is";
    } // pkgs.lib.optionalAttrs (c ? hs-source-dirs) {
      # Otherwise the option's default (`.`).
      hsSourceDirs = c.hs-source-dirs;
    });
  # The `build-depends` of every component a local package declares,
  # planned or not (`dep`, or `pkg:sublib`), keyed by component id
  # (`pkg:lib:pkg`, `pkg:test:t`, ...).  Only `mkFlake`'s `ciJobs` read it.
  componentDependNamesOf = p: pkgs.lib.mapAttrs' (n: v: pkgs.lib.nameValuePair
      (if n == "lib" then "${p.pkg-name}:lib:${p.pkg-name}" else "${p.pkg-name}:${n}") v)
    (p.component-depends or {});
  # `componentDependNames` is the same for every unit of a package in one
  # stage, so only the first unit of each package and stage has it; the
  # others get `{}`, and `subLibrariesOnlyForUnbuilt` takes the union over
  # all units.  (`listToAttrs` keeps the first occurrence of a name.)
  dependNamesReaders = pkgs.lib.listToAttrs (map (p: {
      name = p.id;
      value = null;
    }) (pkgs.lib.attrValues (pkgs.lib.listToAttrs (map (p: {
      name = "${if isTwoStagePlan then haskellLib.planUnitStage p else "host"}/${p.pkg-name}";
      value = p;
    }) partitioned.local))));
  # A Hackage revision of the package's `.cabal` file (the planner writes
  # its `x-revision` as `pkg-cabal-revision`), got when a component is built
  # (no import from derivation), by the plan's hash of it.  Revision 0 is
  # the `.cabal` file in the package's tarball.  Hackage serves each
  # revision by URL.  Other repositories may not (head.hackage, a
  # hackage-repo-tool or hackage-overlay-repo-tool repository, a `file:`
  # one), and some change (head.hackage), so the file comes from the
  # repository's index, which the project fetched already (a `file+noindex`
  # repository has no revisions).  Both are fixed-output derivations with
  # the same name and hash: the same store path either way.
  revisedCabalFile = p:
    if p ? pkg-cabal-revision && p ? pkg-cabal-sha256
      && p.pkg-src.type or "" == "repo-tar"
      && p.pkg-src.repo.type or "" != "local-repo-no-index"
    then
      let name = "${p.pkg-name}-${p.pkg-version}-r${p.pkg-cabal-revision}.cabal";
      in if builtins.match "https?://hackage.haskell.org/?" p.pkg-src.repo.uri != null
        then pkgs.fetchurl {
          inherit name;
          url = addContext p.pkg-src.repo.uri
            + "${pkgs.lib.optionalString (!pkgs.lib.hasSuffix "/" p.pkg-src.repo.uri) "/"}package/${p.pkg-name}-${p.pkg-version}/revision/${p.pkg-cabal-revision}.cabal";
          sha256 = p.pkg-cabal-sha256;
        }
        else haskellLib.cabalFileFromIndex {
          inherit name;
          inherit (p) pkg-name pkg-version;
          sha256 = p.pkg-cabal-sha256;
          indexes = callProjectResults.repositoryIndexes or [];
        }
    else null;
  # A plan from an older planner, without the fields above (a `materialized`
  # plan-nix, or a solve by an older nix-tools): the information is in the
  # Cabal2Nix files beside it (lib/load-cabal-plan-legacy.nix).  A committed
  # plan always has it (overlays/haskell.nix solves older ones).
  planHasPackageInfo = install-plan: builtins.all (p: p.type != "configured" || p ? build-type) install-plan;
  legacyPlan = committedPlan == null
    && (legacyPlanReader || !planHasPackageInfo plan-json-raw.install-plan);
  legacy = import ./load-cabal-plan-legacy.nix { inherit pkgs haskellLib callProjectResults localRootDir; };
  # A unit's package information, from either.  `args` are its package's
  # module args (`argsFor`).
  unitInfo = p: args:
    if legacyPlan then legacy.info p args
    else {
      package = planPackage p;
      component = n: planComponent args p (componentsOf p).${n};
      cabalFile = revisedCabalFile p;
      cabal-generator = if hpackCabalFileFor p == null && hpackGenerated p then "hpack" else null;
      hpackCabalFile = hpackCabalFileFor p;
      componentDependNames = componentDependNamesOf p;
    };
  # A unit's components: a unit of one component carries that component's
  # fields itself.
  componentsOf = p: p.components or { ${p.component-name or "lib"} = p // { exe-depends = p.exe-depends or []; }; };
  # Calculate the packages for a component
  getComponents = info: hsPkgs: p:
    let
      components = componentsOf p;
      # Other than the `lib` and `setup` components, component names
      # have a prefix based on their type.
      componentsWithPrefix = collectionName: prefix:
        pkgs.lib.listToAttrs (pkgs.lib.concatLists (pkgs.lib.mapAttrsToList (n: c:
          pkgs.lib.optional (pkgs.lib.hasPrefix "${prefix}:" n) (
            let
              name = pkgs.lib.removePrefix "${prefix}:" n;
              value = info.component n // {
                buildable = true;
              } // lookupDependencies true hsPkgs (
                    c.depends
                    # If plan.json uses a single unit for this package (build-type: Custom),
                    # then it will leave the package itself out of `c.depends` for the
                    # components of the package.
                    # Haskell.nix builds the components separately so we need
                    # to add the `library` component as a dependency.
                    ++ pkgs.lib.optional (p ? components && p.components ? lib) p.id
                  ) c.exe-depends;
            in { inherit name value; }
          )) components));
    in
      pkgs.lib.mapAttrs componentsWithPrefix haskellLib.componentPrefix
      // pkgs.lib.optionalAttrs (components ? lib) {
        library = info.component "lib" // {
          buildable = true;
        } // lookupDependencies true hsPkgs components.lib.depends components.lib.exe-depends;
      } // pkgs.lib.optionalAttrs (components ? setup) {
        setup = {
          buildable = true;
          # Setup deps run on the build machine.  In a two-stage plan they
          # are build-stage units of THIS plan (see lookupExeDependency);
          # otherwise they come from the pkgsBuildBuild project.  Either way
          # they resolve in BUILD scope (`hostStage = false`): a boot lib
          # here is the compiler-provided build-stage one, never the
          # configured host (cross-target) twin.
        } // lookupDependencies false
               (if isTwoStagePlan then hsPkgs else hsPkgs.pkgsBuildBuild)
               (components.setup.depends or []) (components.setup.exe-depends or []);
      };
  # A local package's directory relative to the project directory (the
  # `subDir` of its `src`), from its relative `pkg-src.path` ...
  localSubDir = p: pkgs.lib.removePrefix "./" (pkgs.lib.removePrefix "/" (pkgs.lib.removeSuffix "/." (pkgs.lib.removeSuffix "/." (
    if pkgs.lib.hasPrefix ".${callProjectResults.src.origSubDir or ""}/" (p.pkg-src.path + "/")
      then pkgs.lib.removePrefix ".${callProjectResults.src.origSubDir or ""}" p.pkg-src.path
      else throw "Unexpected path ${p.pkg-src.path} expected it to start with .${callProjectResults.src.origSubDir or ""}"))));
  # ... and relative to the source root, as `hpackCabalFiles` is keyed
  # (lib/call-cabal-project-to-nix.nix).  Only for relative paths.
  localRootDir = p:
    let d = localSubDir p;
    in pkgs.lib.removePrefix "/"
      ((callProjectResults.src.origSubDir or "") + (if d == "" then "" else "/" + d));

  # ── hpack ──
  #
  # A local package's directory as the source filter leaves it, which is
  # what plan-nix reads (lib/call-cabal-project-to-nix.nix): `{}` for a
  # package outside the source.
  packageEntries = p:
    if p.pkg-src.type or "" == "local" && !pkgs.lib.hasPrefix "/" p.pkg-src.path
      then (callProjectResults.keptEntriesAt or (_: {})) (localRootDir p)
      else {};
  # A local package with a `package.yaml` and no `.cabal` file, which the
  # plan-nix step ran hpack on.  A committed plan records these (its
  # `hpack-generated` package directories), because reading the source
  # would fetch it at eval time when it is not a Nix path (fetchFromGitHub,
  # say): no import from derivation for a committed plan.  The planner
  # could not record it: it reads the `.cabal` file hpack wrote like any
  # other.  A solved plan's source was fetched for plan-nix already.
  hpackGenerated = p:
    (callProjectResults.supportHpack or false)
    && (if committedPlan != null && committedPlan.haskell-nix ? hpack-generated
      then p.pkg-src.type or "" == "local" && !pkgs.lib.hasPrefix "/" p.pkg-src.path
        && builtins.elem (localRootDir p) committedPlan.haskell-nix.hpack-generated
      else hpackGeneratedFromSource p);
  hpackGeneratedFromSource = p:
    let entries = packageEntries p;
    in entries."package.yaml" or null == "regular"
      && !builtins.any (n: pkgs.lib.hasSuffix ".cabal" n) (builtins.attrNames entries);
  # With the project's own `hpack` (`useProjectHpack`), the `.cabal` file it
  # generated, as text (the builders use it rather than running hpack).  The
  # text, not the file in `hpackOutputs`: that output changes with any file
  # of the project, and the package's components (and everything built on
  # them) would be rebuilt every time.
  hpackCabalFileFor = p:
    if (callProjectResults.useProjectHpack or false) && hpackGenerated p
      then (callProjectResults.hpackCabalFiles.${localRootDir p} or {}).text or null
      else null;

  # What a committed plan was solved from: `planInputsHash` (the project
  # file text, `cabalProjectLocal`, `cabalProjectFreeze`, an explicit
  # `index-state`, the compiler) and the hash of each local package's
  # `.cabal` (or `package.yaml`) file.  The package files are read only when
  # the source is a Nix path, which can be read without building anything.
  srcRoot = callProjectResults.src.origSrc or null;
  # As the source filter leaves the package's directory: a filtered out
  # (e.g. gitignored, generated) `.cabal` file is not what was planned.
  localPackageFiles = install-plan: pkgs.lib.listToAttrs (pkgs.lib.concatMap (p:
      let
        dir = localRootDir p;
        base = if dir == "" then srcRoot else srcRoot + "/${dir}";
        prefix = if dir == "" then "" else dir + "/";
        entries = packageEntries p;
        hashOf = file: [ { name = prefix + file; value = builtins.hashFile "sha256" (base + "/${file}"); } ];
      in if entries ? "${p.pkg-name}.cabal" then hashOf "${p.pkg-name}.cabal"
         else if entries ? "package.yaml" then hashOf "package.yaml"
         else [])
    (builtins.filter (p: isLocalUnit p && p.pkg-src.type or "" == "local"
                         && !pkgs.lib.hasPrefix "/" p.pkg-src.path) install-plan));
  # The pkg-config modules the plan's components depend on.
  pkgconfigNames = install-plan: pkgs.lib.unique (pkgs.lib.concatMap (p:
      p.pkgconfig-depends or []
      ++ pkgs.lib.concatMap (c: c.pkgconfig-depends or []) (builtins.attrValues (p.components or {})))
    install-plan);
  fingerprintOf = install-plan: {
    project = planInputsHash;
    packages = if builtins.isPath srcRoot then localPackageFiles install-plan else null;
    # The local files the project text pulls in with `import:`.
    imports = callProjectResults.importedFileHashes or null;
    # The versions of the pkg-config modules the plan uses: Cabal hashes
    # them into the unit ids, so another nixpkgs (zlib 1.3.2 or 1.4) gives
    # another plan, from the same planning inputs.
    pkgconfig = if pkgconfigVersions == null then null
      else pkgs.lib.genAttrs (pkgconfigNames install-plan) (n: pkgconfigVersions.${n} or null);
  };
  # Why the committed plan is stale ([] when it is not).
  staleReasons = extraStaleReasons ++ (
    let
      stored = committedPlan.haskell-nix.fingerprint or {};
      current = fingerprintOf committedPlan.install-plan;
      projectStale = planInputsHash != null && (stored.project or null) != planInputsHash;
      changedIn = field:
        if current.${field} == null || (stored.${field} or null) == null then []
        else builtins.filter (n: (stored.${field}.${n} or null) != (current.${field}.${n} or null))
          (pkgs.lib.unique (builtins.attrNames stored.${field} ++ builtins.attrNames current.${field}));
    in
      pkgs.lib.optional projectStale "the project text, cabalProjectLocal, cabalProjectFreeze, index-state, configureArgs, inputMap, sha256map, extra-hackage-tarballs, compiler, builder or build platform changed"
      ++ map (n: "${n} changed") (changedIn "packages" ++ changedIn "imports")
      # A plan from before pkg-config versions were recorded is stale only
      # if it uses pkg-config modules.
      ++ (if current.pkgconfig == null then []
        else if stored ? pkgconfig then map (n: "pkg-config module ${n} changed") (changedIn "pkgconfig")
        else pkgs.lib.optional (current.pkgconfig != {})
          "it does not record the versions of the pkg-config modules it uses"));
  staleCheck =
    if staleReasons != []
      then throw ("haskell.nix: the committed plan is stale ("
        + pkgs.lib.concatStringsSep ", " staleReasons + ").  Update it with: ${updateHint}")
      else true;

  # The plan with the `haskell-nix` object a committed plan carries.  Only
  # for a solved plan (no `committedPlan`): this is what `project.plans`
  # writes.  Everything else haskell.nix needs is in the plan itself (see
  # `planPackage` above).
  extendedPlan = { header ? {}, ... }:
    if legacyPlan then throw planWithoutPackageInfo
    else plan-json-raw // {
      haskell-nix = header // {
        format = 2;
        fingerprint = fingerprintOf plan-json-raw.install-plan;
      } // pkgs.lib.optionalAttrs (callProjectResults.supportHpack or false) {
        # The package directories hpack ran on (see `hpackGenerated`).
        hpack-generated = pkgs.lib.sort (a: b: a < b) (pkgs.lib.unique (map localRootDir
          (builtins.filter (p: isLocalUnit p && hpackGeneratedFromSource p) plan-json-raw.install-plan)));
      };
    };
  planWithoutPackageInfo = "haskell.nix: the plan.json from plan-nix has no `build-type` for its packages:"
    + " it was made by a make-install-plan too old to write a committed plan (update nix-tools).";
in {
  # This replaces the `plan-nix/default.nix`
  pkgs = (hackage: {
    packages = pkgs.lib.listToAttrs (
      # Include entries for the `pre-existing` packages, but leave them as `null`
      #
      # Two-stage plans skip the shadow dedup above, so a BUILD-stage
      # installed unit can share its id with a HOST configured one (the
      # stable-haskell dummy dumps now report the same deterministic
      # bare ids the plan elaborates for local boot libs —
      # `Cabal-3.17.0.1` both as build-stage installed and as the local
      # host unit).  `listToAttrs` is first-wins, so the null revision
      # would swallow the configured entry's real definition and every
      # consumer crashes on `src = null`.  The configured entry must
      # own the key; the build-stage installed unit needs no package
      # definition (it is compiler-provided).
      map (p: {
          name = p.id;
          value.revision = null;
        }) (pkgs.lib.filter (p: !(configuredById ? ${p.id})) partitioned.preExisting)
      # The other packages that are not part of the project itself.
      ++ map (p: {
          name = p.id;
          value.revision =
            {hsPkgs, ...}@args':
              let
                args = argsFor p args';
                info = unitInfo p args;
              in pkgs.lib.optionalAttrs (p ? pkg-src-sha256) {
                sha256 = p.pkg-src-sha256;
              } // pkgs.lib.optionalAttrs (p.pkg-src.type or "" == "source-repo") {
                # Replace the source repository packages with versions created when
                # parsing the `cabal.project` file.
                #
                # The package is built inside the whole repository (`origSrc`)
                # rather than from its `subdir` alone, so relative references
                # out of the subdir (e.g. co-log's `co-log-polysemy/LICENSE ->
                # ../LICENSE`, #1134) still resolve.  `filterPath` is the
                # identity because the repository is already in the store:
                # filtering it would read the whole tree at eval time, and
                # component cleaning would drop the targets of such symlinks.
                src =
                  let
                    inherit (p.pkg-src.source-repo) location subdir;
                    repo'' = pkgs.lib.lists.elemAt callProjectResults.sourceRepos (pkgs.lib.strings.toInt location);
                    # An `inputMap` entry may be a plain Nix path.  The identity
                    # `filterPath` below would leave it as a local path (not
                    # copied to the store), so copy it here.
                    repo' = if builtins.isPath repo''
                      then builtins.path { path = repo''; name = "source"; }
                      else repo'';
                    # `src` is no longer a string, so the `apply` of the `src`
                    # option (modules/package.nix) cannot add the store path
                    # context the component derivations need.  Add it here.
                    storeDirMatch = builtins.match "(${builtins.storeDir}/[^/]+).*" repo';
                    repo =
                      if builtins.isString repo' && builtins.getContext repo' == { } && storeDirMatch != null
                        then builtins.appendContext repo' { ${builtins.head storeDirMatch} = { path = true; }; }
                        else repo';
                    # `normalizeRelativePath` cannot handle a path above the
                    # repository root, so reject that with a clear message.
                    escapesRepo = (builtins.foldl' (acc: x:
                        if acc.escapes then acc
                        else if x == ".." then { depth = acc.depth - 1; escapes = acc.depth == 0; }
                        else { depth = acc.depth + 1; escapes = false; })
                      { depth = 0; escapes = false; }
                      (pkgs.lib.filter (x: x != "" && x != ".") (pkgs.lib.splitString "/" subdir))).escapes;
                    subDir =
                      if escapesRepo
                        then throw "source-repository-package subdir `${subdir}` of package ${p.pkg-name} is outside the repository"
                        else pkgs.lib.removeSuffix "/" (haskellLib.normalizeRelativePath subdir);
                  in haskellLib.appendSubDir {
                    src = { outPath = repo; filterPath = { path, ... }: path; };
                    inherit subDir;
                    includeSiblings = true;
                  };
              } // pkgs.lib.optionalAttrs (p.pkg-src.type or "" == "repo-tar") {
                src = if p.pkg-src.repo.type or "" == "local-repo-no-index"
                  then
                    # A `file+noindex` repository: a directory of tarballs,
                    # which the plan names (see `parseNoIndexRepositoryBlock`
                    # in lib/cabal-project-parser.nix).  Fetched by the plan's
                    # hash, so the source does not depend on the rest of the
                    # directory (without a hash, it is the file in it).
                    let
                      repoName = haskellLib.noIndexRepoName p.pkg-src.repo.path;
                      dir = callProjectResults.noIndexRepos.${repoName} or (throw
                        "No `file+noindex` repository `${repoName}` for ${p.pkg-name} (from ${p.pkg-src.repo.path} in plan.json)");
                      tarball = "${dir}/${p.pkg-name}-${p.pkg-version}.tar.gz";
                    in pkgs.lib.mkDefault (
                      if p ? pkg-src-sha256
                        then pkgs.fetchurl { url = "file://${tarball}"; sha256 = p.pkg-src-sha256; }
                        else tarball)
                  else pkgs.lib.mkDefault (pkgs.fetchurl {
                   # repo.uri might look like file:/nix/store/xxx; using addContext, we let nix know about the dependency on
                   # /nix/store/xxx.  Otherwise we can run into the situation where nix won't be able to access the dependencies needed to build. (e.g. the /nix/store/xxx path).
                  url = addContext p.pkg-src.repo.uri + "${pkgs.lib.optionalString (!pkgs.lib.hasSuffix "/" p.pkg-src.repo.uri) "/"}package/${p.pkg-name}-${p.pkg-version}.tar.gz";
                  sha256 = p.pkg-src-sha256;
                });
              } // pkgs.lib.optionalAttrs (info.cabalFile != null) {
                package-description-override = info.cabalFile;
              } // {
                flags = p.flags; # Use the flags from `plan.json`
                components = getComponents info hsPkgs p;
                package = info.package // {
                  identifier = { name = p.pkg-name; version = p.pkg-version; id = p.id; };
                  isProject = false;
                };
              };
        }) partitioned.nonLocal);
    compiler = {
      inherit (selectedCompiler) version;
    };
  });
  # Packages in the project (those that are both configured and local)
  extras = (_hackage: {
    packages = pkgs.lib.listToAttrs (
      map (p: {
          name = p.id;
          value =
            {hsPkgs, ...}@args':
              let args = argsFor p args';
                  info = unitInfo p args;
                  hpackCabalFile = info.hpackCabalFile;
              in pkgs.lib.optionalAttrs (p ? pkg-src-sha256) {
                sha256 = p.pkg-src-sha256;
              } // pkgs.lib.optionalAttrs (info.cabal-generator != null) {
                # The builders run hpack.
                inherit (info) cabal-generator;
              } // pkgs.lib.optionalAttrs (hpackCabalFile != null) {
                # The `.cabal` file the project's own `hpack` generated for
                # this package directory (lib/call-cabal-project-to-nix.nix),
                # which is also what plan-to-nix read: build with it rather
                # than running hpack again.  A default, so that a user's own
                # override still wins.
                package-description-override = pkgs.lib.mkDefault hpackCabalFile;
              } // pkgs.lib.optionalAttrs (p.pkg-src.type or "" == "local") {
                # Find the `src` location based on `p.pkg-src.path`
                src = if pkgs.lib.hasPrefix "/" p.pkg-src.path
                  then p.pkg-src.path # Absolute path
                  else haskellLib.appendSubDir {
                    # Relative to the project path
                    inherit (callProjectResults) src;
                    subDir = localSubDir p;
                    includeSiblings = true; # Filtering sibling dirs of the package dir is done in the
                                            # component builder so that relative paths can be used to
                                            # reference project directories not in the package subDir.
                  };
              } // {
                flags = p.flags; # Use the flags from `plan.json`
                components = getComponents info hsPkgs p;
                package = info.package // {
                  identifier = { name = p.pkg-name; version = p.pkg-version; id = p.id; };
                  componentDependNames =
                    if dependNamesReaders ? ${p.id}
                      then info.componentDependNames
                      else {};
                  isProject = true;
                };
              };
        }) partitioned.local);
  });
  inherit extendedPlan staleReasons;
  # The pkg-config versions the plan used (as its fingerprint records them).
  pkgconfigFingerprint = (fingerprintOf plan-json-raw.install-plan).pkgconfig;
  modules = [
    { inherit plan-json; }
    (import ../modules/install-plan/configure-args.nix)
    (import ../modules/install-plan/non-reinstallable.nix)
    (import ../modules/install-plan/override-package-by-name.nix)
    (import ../modules/install-plan/planned.nix { inherit (haskellLib) componentPrefix; })
    (import ../modules/install-plan/redirect.nix)
  ];
}

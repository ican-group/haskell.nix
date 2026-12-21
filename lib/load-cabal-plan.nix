{haskellLib, pkgs}:
{ callProjectResults, selectedCompiler
, # A committed plan (`plans` project option): plan.json with a top-level
  # `haskell-nix` object holding, per package, the information otherwise read
  # from plan-nix's Cabal2Nix files (see `committedInfoFor` below).  When
  # given, nothing here reads the plan-nix output, so no plan is solved.
  committedPlan ? null
, # The hash of the project's planning inputs, compared with the one stored
  # in `committedPlan` (and stored by `extendedPlan`).
  planInputsHash ? null
, # The update command to name when a committed plan is stale.
  updateHint ? ""
, # Maps the store paths in a committed plan's repository URIs to this
  # evaluation's (see overlays/haskell.nix).
  renameStorePaths ? (s: s)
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
  # HOST platform, so reading a build-machine unit's Cabal2Nix file with them
  # answers its `os(..)`/`arch(..)` conditions for the target and resolves
  # its system and pkg-config deps from the target's package set -- while the
  # unit is compiled natively (comp-v2-builder's `isBuildStageUnit`) and
  # cabal solves it for the build machine.  Swap in the build platform's
  # answers instead, so its component config, its realized `libs` /
  # `frameworks` / `pkgconfig`, and its `pkgconfNames` all agree with that
  # solve.  Bound once per plan; a no-op for single-stage plans.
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
  # The pkg-config names a package's `.cabal` file declares under the plan's
  # flags: its Cabal2Nix term read with an empty map, so every name falls to
  # the handler, which returns it.
  pkgconfNamesOf = file: args: if file == null then [] else
    pkgs.lib.concatMap pkgs.lib.concatLists (pkgs.lib.catAttrs "pkgconfig"
      (haskellLib.getAllComponents (import file (args // {
        hsPkgs = {}; pkgconfPkgs = {};
        errorHandler = args.errorHandler // { pkgConfDepError = name: [ name ]; };
      }))));
  # The `build-depends` of every component a package's `.cabal` file
  # declares, planned or not, under the plan's flags.  Read like
  # `pkgconfNamesOf`: with an empty `hsPkgs` every dependency falls to
  # `buildDepError`, which returns its Cabal name (`dep`, or `pkg:sublib`).
  # Keyed by component id (`pkg:lib:pkg`, `pkg:test:t`, ...).  Only the
  # `depends` lists are forced, and each entry is an `or`-guarded lookup
  # falling to `buildDepError`, so the read cannot fail where the package's
  # real import does not.  It stays lazy: only `mkFlake`'s `ciJobs` force it.
  componentDependNamesOf = name: file: args:
    componentDependNamesOfValue name (import file (args // {
      hsPkgs = {};
      errorHandler = args.errorHandler // { buildDepError = dep: dep; };
    }));
  componentDependNamesOfValue = name: value:
    let
      components = if value == null then {} else value.components or {};
      namesOf = c: pkgs.lib.filter builtins.isString (c.depends or []);
    in pkgs.lib.optionalAttrs ((components.library or null) != null) {
        "${name}:lib:${name}" = namesOf components.library;
      }
      // pkgs.lib.concatMapAttrs (collection: prefix:
          pkgs.lib.mapAttrs' (n: c: pkgs.lib.nameValuePair "${name}:${prefix}:${n}" (namesOf c))
            (components.${collection} or {}))
        haskellLib.componentPrefix;
  # `componentDependNames` is the same for every unit of a package in one
  # stage, so only the first unit of each package and stage reads it; the
  # others get `{}`, and `subLibrariesOnlyForUnbuilt` takes the union over
  # all units.  (`listToAttrs` keeps the first occurrence of a name.)
  dependNamesReaders = pkgs.lib.listToAttrs (map (p: {
      name = p.id;
      value = null;
    }) (pkgs.lib.attrValues (pkgs.lib.listToAttrs (map (p: {
      name = "${if isTwoStagePlan then haskellLib.planUnitStage p else "host"}/${p.pkg-name}";
      value = p;
    }) partitioned.local))));
  # Calculate the packages for a component
  getComponents = cabal2nixComponents: hsPkgs: p:
    let
      components = p.components or { ${p.component-name or "lib"} = { inherit (p) depends; exe-depends = p.exe-depends or []; }; };
      # Other than the `lib` and `setup` components, component names
      # have a prefix based on their type.
      componentsWithPrefix = collectionName: prefix:
        pkgs.lib.listToAttrs (pkgs.lib.concatLists (pkgs.lib.mapAttrsToList (n: c:
          pkgs.lib.optional (pkgs.lib.hasPrefix "${prefix}:" n) (
            let
              name = pkgs.lib.removePrefix "${prefix}:" n;
              value = (if cabal2nixComponents == null then {} else cabal2nixComponents.${collectionName}.${name}) // {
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
        library = (if cabal2nixComponents == null then {} else cabal2nixComponents.library) // {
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
  # We use unsafeDiscardStringContext to ensure that we don't query this derivation when importing
  # each package. The cost can be very high when using a remote store, as we need to do a network call.
  nixFilesDir = builtins.unsafeDiscardStringContext callProjectResults.projectNix.outPath + callProjectResults.src.origSubDir or "";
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

  # ── Committed plans (the `plans` project option) ──────────────────────
  #
  # The Cabal2Nix file plan-to-nix wrote for a unit.
  nonLocalFile = p:
    if builtins.pathExists (nixFilesDir + "/cabal-files/${p.pkg-name}.nix")
      then nixFilesDir + "/cabal-files/${p.pkg-name}.nix"
    else if builtins.pathExists (nixFilesDir + "/.plan.nix/${p.pkg-name}.nix")
      then nixFilesDir + "/.plan.nix/${p.pkg-name}.nix"
    else null;
  isLocalUnit = p: p.type == "configured" && p.style == "local";
  cabal2nixFile = p:
    if isLocalUnit p then nixFilesDir + "/.plan.nix/${p.pkg-name}.nix" else nonLocalFile p;

  # The units of a package share its Cabal2Nix file and (within a stage) its
  # flags, so the committed plan stores the information once per package.
  # The flags are in the key too, as a single-stage plan can solve the same
  # version twice (once for a setup or build-tool qualifier) with others.
  infoKey = p:
    (if isTwoStagePlan then haskellLib.planUnitStage p + "/" else "")
    + "${p.pkg-name}-${p.pkg-version}"
    + (if (p.flags or {}) == {} then ""
       else "-" + builtins.substring 0 8 (builtins.hashString "sha256" (builtins.toJSON p.flags)));

  # Evaluate a Cabal2Nix file to plain data.  Its `os(..)`, `arch(..)`,
  # `impl(..)` and `flag(..)` conditions are answered by `args`, which is all
  # a plan fixes; the references it makes to other packages are left as
  # `{ __hn = <errorHandler function>; name; }` markers, which `rehydrate`
  # turns back into the expressions Cabal2Nix writes for them.
  markerHandler = pkgs.lib.genAttrs
    [ "buildDepError" "sysDepError" "pkgConfDepError" "exeDepError"
      "legacyExeDepError" "setupDepError" "buildToolDepError" ]
    (k: name: { __hn = k; inherit name; });
  serializeCabal2nix = file: args:
    if file == null then null else
    let c = import file (args // {
          hsPkgs = {}; pkgconfPkgs = {}; pkgs = { inherit (pkgs) lib; };
          errorHandler = markerHandler;
        });
    in { inherit (c) package components; }
      // pkgs.lib.optionalAttrs (c ? package-description-override) { inherit (c) package-description-override; }
      // pkgs.lib.optionalAttrs (c ? cabal-generator) { inherit (c) cabal-generator; };

  # The inverse of `serializeCabal2nix`, given the package's module `args`:
  # each marker becomes the lookup (with its error fallback) that Cabal2Nix
  # generates for that kind of reference.
  rehydrate = args:
    let
      e = args.errorHandler;
      at = builtins.elemAt;
      resolve = m:
        let n = m.name; parts = pkgs.lib.splitString ":" n; two = builtins.length parts == 2; in
        if m.__hn == "sysDepError" then args.pkgs.${n} or (e.sysDepError n)
        else if m.__hn == "pkgConfDepError" then args.pkgconfPkgs.${n} or (e.pkgConfDepError n)
        else if m.__hn == "buildDepError" then
          (if two then args.hsPkgs.${at parts 0}.components.sublibs.${at parts 1} or (e.buildDepError n)
           else args.hsPkgs.${n} or (e.buildDepError n))
        else if m.__hn == "buildToolDepError" then
          (if two
           then args.hsPkgs.pkgsBuildBuild.${at parts 0}.components.exes.${at parts 1}
                  or (args.pkgs.pkgsBuildBuild.${at parts 0} or (e.buildToolDepError n))
           else args.hsPkgs.pkgsBuildBuild.${n} or (args.pkgs.pkgsBuildBuild.${n} or (e.buildToolDepError n)))
        else if m.__hn == "setupDepError" then
          args.hsPkgs.pkgsBuildBuild.${n} or (args.pkgs.pkgsBuildBuild.${n} or (e.setupDepError n))
        else e.${m.__hn} n;
      go = v:
        if builtins.isAttrs v then (if v ? __hn then resolve v else builtins.mapAttrs (_: go) v)
        else if builtins.isList v then map go v
        else v;
    in go;

  committedInfoFor = p: committedPlan.haskell-nix.packages.${infoKey p} or null;
  committedCabal2nix = args: p:
    let i = committedInfoFor p; in
    if i == null || i.cabal2nix == null then null else rehydrate args i.cabal2nix;

  # `pkgconfNamesOf` / `componentDependNamesOf` for either source.
  pkgconfNamesFor = p: file: args:
    if committedPlan == null then pkgconfNamesOf file args
    else let c = committedCabal2nix (args // {
                hsPkgs = {}; pkgconfPkgs = {};
                errorHandler = args.errorHandler // { pkgConfDepError = name: [ name ]; };
              }) p;
         in if c == null then []
            else pkgs.lib.concatMap pkgs.lib.concatLists
              (pkgs.lib.catAttrs "pkgconfig" (haskellLib.getAllComponents c));
  componentDependNamesFor = p: file: args:
    if committedPlan == null then componentDependNamesOf p.pkg-name file args
    else componentDependNamesOfValue p.pkg-name (committedCabal2nix (args // {
        hsPkgs = {};
        errorHandler = args.errorHandler // { buildDepError = dep: dep; };
      }) p);

  # The `.cabal` file the project's `hpack` generated for a local package.
  hpackCabalFileFor = p:
    if committedPlan != null then (committedInfoFor p).hpackCabalFile or null
    else if p.pkg-src.type or "" == "local"
      && (callProjectResults.hpackCabalFiles or {}) != {}
      && !pkgs.lib.hasPrefix "/" p.pkg-src.path
      && callProjectResults.hpackCabalFiles ? ${localRootDir p}
    then callProjectResults.hpackCabalFiles.${localRootDir p}.text
    else null;

  # What a committed plan was solved from: `planInputsHash` (the project
  # file text, `cabalProjectLocal`, `cabalProjectFreeze`, an explicit
  # `index-state`, the compiler) and the hash of each local package's
  # `.cabal` (or `package.yaml`) file.  The package files are read only when
  # the source is a Nix path, which can be read without building anything.
  srcRoot = callProjectResults.src.origSrc or null;
  localPackageFiles = install-plan: pkgs.lib.listToAttrs (pkgs.lib.concatMap (p:
      let
        dir = localRootDir p;
        base = if dir == "" then srcRoot else srcRoot + "/${dir}";
        prefix = if dir == "" then "" else dir + "/";
        cabal = base + "/${p.pkg-name}.cabal";
        yaml = base + "/package.yaml";
      in if builtins.pathExists cabal
           then [ { name = prefix + "${p.pkg-name}.cabal"; value = builtins.hashFile "sha256" cabal; } ]
         else if builtins.pathExists yaml
           then [ { name = prefix + "package.yaml"; value = builtins.hashFile "sha256" yaml; } ]
         else [])
    (builtins.filter (p: isLocalUnit p && p.pkg-src.type or "" == "local"
                         && !pkgs.lib.hasPrefix "/" p.pkg-src.path) install-plan));
  fingerprintOf = install-plan: {
    project = planInputsHash;
    packages = if builtins.isPath srcRoot then localPackageFiles install-plan else null;
  };
  staleCheck =
    let
      stored = committedPlan.haskell-nix.fingerprint or {};
      current = fingerprintOf committedPlan.install-plan;
      projectStale = planInputsHash != null && (stored.project or null) != planInputsHash;
      changed =
        if current.packages == null || (stored.packages or null) == null then []
        else builtins.filter (n: (stored.packages.${n} or null) != (current.packages.${n} or null))
          (pkgs.lib.unique (builtins.attrNames stored.packages ++ builtins.attrNames current.packages));
    in
      if projectStale || changed != []
        then throw ("haskell.nix: the committed plan is stale ("
          + pkgs.lib.concatStringsSep ", " (
              pkgs.lib.optional projectStale "the cabal.project, cabalProjectLocal, cabalProjectFreeze, index-state or compiler changed"
              ++ map (n: "${n} changed") changed)
          + ").  Update it with: ${updateHint}")
        else true;

  # The plan with the `haskell-nix` object a committed plan carries.  Only
  # for a solved plan (no `committedPlan`): this is what `project.plans`
  # writes.  `system` and `compiler` are the package set's (`config.cabal`).
  extendedPlan = { system, compiler, header ? {} }:
    let
      hostArgs = { inherit system compiler; config = {}; };
      argsOf = p:
        if isTwoStagePlan && haskellLib.planUnitStage p == "build"
          then hostArgs // { inherit (buildMachineArgs) system compiler; }
          else hostArgs;
      entry = p: {
        name = infoKey p;
        value = {
          cabal2nix = serializeCabal2nix (cabal2nixFile p) (argsOf p // { flags = p.flags or {}; });
          hpackCabalFile = if isLocalUnit p then hpackCabalFileFor p else null;
        };
      };
    in plan-json-raw // {
      haskell-nix = header // {
        format = 1;
        fingerprint = fingerprintOf plan-json-raw.install-plan;
        packages = pkgs.lib.listToAttrs (map entry
          (builtins.filter (p: p.type == "configured") plan-json-raw.install-plan));
      };
    };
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
                # Read the output of `Cabal2Nix.hs`.  We need it for information not
                # in the `plan.json` file.
                file = nonLocalFile p;
                cabal2nix =
                  if committedPlan != null
                    then (let c = committedCabal2nix args p; in
                      if c != null then c
                      else __trace "WARNING no package information for ${p.pkg-name} in the committed plan." {})
                  else if file != null then import file (args // { hsPkgs = {}; })
                  else
                    # TODO make this an error?
                    __trace "WARNING no `.nix` file for ${p.pkg-name} in ${nixFilesDir}." {};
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
              } // pkgs.lib.optionalAttrs (cabal2nix ? package-description-override && p.pkg-version == cabal2nix.package.identifier.version) {
                # Use the `.cabal` file from the `Cabal2Nix` if it for the matching
                # version of the package (the one in the plan).
                inherit (cabal2nix) package-description-override;
              } // {
                flags = p.flags; # Use the flags from `plan.json`
                components = getComponents cabal2nix.components hsPkgs p;
                package = cabal2nix.package // {
                  identifier = { name = p.pkg-name; version = p.pkg-version; id = p.id; };
                  pkgconfNames = pkgconfNamesFor p file args;
                  isProject = false;
                  setup-depends = []; # The correct setup depends will be in `components.setup.depends`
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
                  file = nixFilesDir + "/.plan.nix/${p.pkg-name}.nix";
                  cabal2nix =
                    if committedPlan != null
                      then (let c = committedCabal2nix args p; in
                        if c != null then c
                        else throw "haskell.nix: the committed plan has no package information for ${p.pkg-name}.  Update it with: ${updateHint}")
                      else import file (args // { hsPkgs = {}; });
                  hpackCabalFile = hpackCabalFileFor p;
              in pkgs.lib.optionalAttrs (p ? pkg-src-sha256) {
                sha256 = p.pkg-src-sha256;
              } // pkgs.lib.optionalAttrs (p.pkg-src.type or "" == "local" && cabal2nix ? cabal-generator) {
                inherit (cabal2nix) cabal-generator;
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
                components = getComponents cabal2nix.components hsPkgs p;
                package = cabal2nix.package // {
                  identifier = { name = p.pkg-name; version = p.pkg-version; id = p.id; };
                  pkgconfNames = pkgconfNamesFor p file args;
                  componentDependNames =
                    if dependNamesReaders ? ${p.id}
                      then componentDependNamesFor p file args
                      else {};
                  isProject = true;
                  setup-depends = []; # The correct setup depends will be in `components.setup.depends`
                };
              };
        }) partitioned.local);
  });
  inherit extendedPlan;
  modules = [
    { inherit plan-json; }
    (import ../modules/install-plan/configure-args.nix)
    (import ../modules/install-plan/non-reinstallable.nix)
    (import ../modules/install-plan/override-package-by-name.nix)
    (import ../modules/install-plan/planned.nix { inherit (haskellLib) componentPrefix; })
    (import ../modules/install-plan/redirect.nix)
  ];
}

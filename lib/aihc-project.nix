# `aihcProject'`: a project built by AIHC from its `aihc.lock`.
#
# AIHC has its own solver and store and never runs Setup.hs, so there is no
# plan-nix and no package set here.  The lock is the plan (see lib/aihc.nix):
# it lists, per platform, the core, Hackage and local packages, with the
# hashes of the Hackage releases.  Evaluation reads the lock and the `.cabal`
# files of the local packages (for their component names) and nothing else.
#
# The result has the familiar subset of a haskell.nix project:
#   hsPkgs.<pkg>.components.{library,exes,tests}, hsPkgs.<pkg>.checks,
#   checks, shellFor, shell, flake', flake, aihcLock.update, appendModule.
# `components.library` is the package's entry in the aihc store; it is only
# of use to aihc.
{ pkgs, haskellLib }:
projectModule:
let
  inherit (pkgs) lib;
  userModules = if builtins.isList projectModule then projectModule else [projectModule];

  aihcPlatforms = import ./aihc-platforms.nix { inherit lib; };

  # Every option a haskell.nix project function knows.  Those AIHC has no use
  # for are declared (as stubs) so that setting one gives the error below,
  # not "option does not exist" or, worse, nothing at all.  Reading the
  # names evaluates no option values.
  # (stack-project.nix and cabal-project.nix both declare
  # `compiler-nix-name`, so they are read one at a time.)
  optionNamesOf = projectType: builtins.attrNames (lib.evalModules {
    modules = [
      (import ../modules/project-common.nix)
      (import projectType)
      (import ../modules/project.nix)
      { _module.args.pkgs = pkgs; }
    ];
  }).options;
  allOptionNames = lib.unique (optionNamesOf ../modules/stack-project.nix ++ optionNamesOf ../modules/cabal-project.nix);
  commonOptionNames = builtins.attrNames (lib.evalModules {
    modules = [ (import ../modules/project-common.nix) { _module.args.pkgs = pkgs; } ];
  }).options;
  aihcOptionNames = builtins.attrNames (lib.evalModules {
    modules = [ (import ../modules/aihc-project.nix) { _module.args.pkgs = pkgs; } ];
  }).options;
  supported = [
    "_module" "name" "src" "evalSrc" "evalSystem" "evalPackages" "crossPlatforms"
    "shell" "flake" "hsPkgs" "silenceOrgMoveWarning" "projectFileName" "compiler-nix-name"
  ] ++ aihcOptionNames;
  # project-common.nix declares these, so they cannot be stubbed; a
  # definition above their default (priority 1500) is the user's.
  unsupportedCommon = lib.subtractLists supported commonOptionNames;
  # The cabal and stack project options.
  unsupportedOther = lib.subtractLists (supported ++ commonOptionNames) allOptionNames;

  stubModule = { lib, ... }: {
    _file = "haskell.nix/lib/aihc-project.nix";
    options = lib.genAttrs unsupportedOther (_: lib.mkOption {
      type = lib.types.unspecified;
      internal = true;
      visible = false;
    }) // {
      compiler-nix-name = lib.mkOption {
        type = lib.types.str;
        default = "aihc";
        description = "Must be \"aihc\" (the default) for an AIHC project.";
      };
    };
  };

  updateAppName = "aihc-lock-update";
  updateHint = "run the update app of the project (`nix run .#${updateAppName}`, or the `aihcLock.update` attribute of the project), which runs `aihc plan . --update` for each aihc target, then commit aihc.lock";

in haskellLib.evalProjectModule ../modules/aihc-project.nix (userModules ++ [ stubModule ]) (
  { config, options, ... }:
  let
    # The one place that rejects what does not apply to an AIHC project.
    misused =
      builtins.filter (n: options.${n}.isDefined) unsupportedOther
      ++ builtins.filter (n: options.${n}.highestPrio < 1500) unsupportedCommon;
    checked =
      if config.compiler-nix-name != "aihc"
        then throw "haskell-nix.aihcProject': `compiler-nix-name` is \"${config.compiler-nix-name}\"; an AIHC project needs \"aihc\" (or leave it out)."
      else if misused != []
        then throw ("haskell-nix.aihcProject': these options do not apply to an AIHC project (it is planned by its aihc.lock and built by aihc, not cabal or GHC): "
          + lib.concatStringsSep ", " misused)
      else true;
    guard = x: builtins.seq checked x;

    hostPlatform = pkgs.stdenv.hostPlatform;
    isCross = hostPlatform != pkgs.stdenv.buildPlatform;
    # aihc runs on the build platform.
    aihc = if config.aihc != null then config.aihc else pkgs.buildPackages.haskell-nix.aihc;

    tool = name: version:
      pkgs.buildPackages.haskell-nix.tool' config.evalSystem "ghc912" name version;
    buildTools = {
      happy = tool "happy" "2.1.5";
      alex = tool "alex" "3.5.2.0";
      hsc2hs = tool "hsc2hs" "0.68.10";
    } // config.buildTools;

    aihcLib =
      if isCross
        then throw "haskell-nix.aihcProject': cross compilation of AIHC projects is not supported yet (the build platform is ${pkgs.stdenv.buildPlatform.config}, the host ${hostPlatform.config}).  The lock can still have plans for other platforms; see `lockTargets`."
        else import ./aihc.nix {
          inherit pkgs aihc;
          inherit (config) buildFlags localBuildFlags systemLibraries;
          inherit (buildTools) happy alex hsc2hs;
          lockUpdateHint = updateHint;
        };

    lockFile = if config.lockFile != null then config.lockFile else "${config.evalSrc}/aihc.lock";
    src = config.src;
    locked = aihcLib.forLock lockFile;
    localEntries = builtins.filter (entry: entry.source == "local") locked.entries;

    readSrc = file: builtins.readFile "${config.evalSrc}/${file}";
    srcHas = file: builtins.pathExists "${config.evalSrc}/${file}";

    # The plain directories of the `packages:` field of cabal.project (its
    # globs and URLs are left out); used only to find local packages.
    projectPackageDirs =
      if !(srcHas "cabal.project") then []
      else
        let
          lines = lib.splitString "\n" (readSrc "cabal.project");
          go = acc: inField: ls:
            if ls == [] then acc
            else
              let l = builtins.head ls; rest = builtins.tail ls;
                  m = builtins.match "[Pp]ackages:(.*)" l;
                  cont = builtins.match "[ \t]+(.*)" l;
              in if m != null then go (acc ++ [ (builtins.head m) ]) true rest
                else if inField && cont != null then go (acc ++ cont) true rest
                else go acc false rest;
          words = lib.concatMap (s: builtins.filter (w: builtins.isString w && w != "") (builtins.split "[ \t,]+" s)) (go [] false lines);
        in map (lib.removeSuffix "/") (map (lib.removePrefix "./")
          (builtins.filter (w: builtins.match ".*[*:].*" w == null && !(lib.hasSuffix ".cabal" w)) words));

    packageDir = name:
      config.packageDirs.${name} or (
        let candidates = [ "." name ] ++ projectPackageDirs;
            found = builtins.filter (dir: srcHas "${dir}/${name}.cabal") candidates;
        in if found != [] then builtins.head found
          else throw "haskell-nix.aihcProject': no ${name}.cabal for the local package ${name} of the lock in ${lib.concatStringsSep ", " candidates}; set `packageDirs.${name}`.");

    # The component names of a `.cabal` file, from its section headers.
    cabalComponents = text:
      let
        lines = map lib.toLower (lib.splitString "\n" text);
        named = kind: lib.concatMap (l:
          let m = builtins.match "${kind}[ \t]+([a-z0-9._-]+)[ \t]*" l; in lib.optional (m != null) (builtins.head m)) lines;
      in {
        library = builtins.any (l: builtins.match "library[ \t]*" l != null) lines;
        exes = named "executable";
        tests = named "test-suite";
      };

    withId = pkgName: kind: cname: drv: drv // {
      exePath = "${drv}/bin/${cname}";
      identifier = { name = pkgName; component-id = "${pkgName}:${kind}:${cname}"; };
      passthru = (drv.passthru or {}) // { identifier.component-id = "${pkgName}:${kind}:${cname}"; };
    };

    mkPackage = entry:
      let
        name = entry.name;
        dir = packageDir name;
        input = if dir == "." then "." else "./${dir}";
        comps = cabalComponents (readSrc "${dir}/${name}.cabal");
        exes = lib.genAttrs comps.exes (exe: withId name "exe" exe (aihcLib.buildPackage {
          name = "${name}-exe-${exe}";
          inherit src lockFile input;
          executables = [ exe ];
        }));
        tests = lib.genAttrs comps.tests (test: withId name "test" test (aihcLib.buildTest {
          name = "${name}-test-${test}";
          inherit src lockFile input;
          package = name;
          testSuite = test;
        }));
      in {
        identifier = { inherit name; inherit (entry) version; };
        inherit (entry) version;
        components = { inherit exes tests; }
          // lib.optionalAttrs comps.library {
            library = withId name "lib" name (aihcLib.buildLibrary {
              name = "${name}-lib";
              inherit src lockFile input;
              package = name;
              inherit (entry) version;
            });
          };
        checks = lib.mapAttrs (test: drv: withId name "test" test (pkgs.runCommand "${name}-test-${test}-check" {} ''
          ${drv}/bin/${test} | tee $out
        '')) tests;
      };

    hsPkgs = builtins.listToAttrs (map (entry: { inherit (entry) name; value = mkPackage entry; }) localEntries);

    collect = f: lib.foldl' (acc: p: acc // lib.mapAttrs' (_: c: lib.nameValuePair c.identifier.component-id c) (f p)) {} (builtins.attrValues hsPkgs);

    # The targets the update app plans: lockTargets plus the cross platforms.
    lockTargets = lib.unique (config.lockTargets
      ++ map (p: (aihcPlatforms.forPlatform p.stdenv.hostPlatform).target) (config.crossPlatforms pkgs.pkgsCross));

    lockUpdate = pkgs.buildPackages.writeShellApplication {
      name = updateAppName;
      runtimeInputs = [ aihc ];
      # Run in the project directory (or the one given).  `aihc plan`
      # downloads the Hackage metadata it needs and rewrites the platform's
      # section of aihc.lock; it builds nothing.
      text = ''
        input=''${1:-.}
        shift || true
        for target in ${lib.escapeShellArgs (map (t: (aihcPlatforms.forTarget t).target) lockTargets)}; do
          echo "${updateAppName}: planning $input for $target" >&2
          aihc plan "$input" --update --target "$target" "$@" > /dev/null
        done
        echo "${updateAppName}: commit aihc.lock" >&2
      '';
    };

    # A shell with aihc and a writable aihc store, filled with links to the
    # entries of every locked dependency, so that `aihc build` works offline.
    # The store lives in $AIHC_CACHE_HOME (default .aihc-shell in the
    # directory the shell starts in): the `aihc` of the shell runs the real
    # one with XDG_CACHE_HOME set to it, and aihc keeps its store and its
    # Hackage downloads there.  The entries were built with `buildFlags`
    # (default -O1); an `aihc build` with other options builds its own.
    shellFor = { name ? "${config.name}-aihc-shell", buildInputs ? [], nativeBuildInputs ? [], shellHook ? "", passthru ? {}, ... }@args:
      let
        extra = builtins.removeAttrs args [ "name" "buildInputs" "nativeBuildInputs" "shellHook" "passthru" ];
        aihcWrapper = pkgs.buildPackages.writeShellScriptBin "aihc" ''
          export XDG_CACHE_HOME="''${AIHC_CACHE_HOME:?AIHC_CACHE_HOME is set by the shellHook of the aihc shell}"
          exec ${aihc}/bin/aihc "$@"
        '';
        fill = pkgs.buildPackages.writeShellScript "aihc-shell-fill-store" ''
          set -eu
          XDG_CACHE_HOME="$AIHC_CACHE_HOME"
          TMPDIR="$AIHC_CACHE_HOME/aihc"
          mkdir -p "$TMPDIR"
          if [ ! -e "$TMPDIR/.filled-${builtins.baseNameOf (toString locked.store)}" ]; then
            rm -rf "$TMPDIR/store"
            ${aihcLib.linkCommands [ locked.store ]}
            # Each aihc process writes its build cache here.
            rm -rf "$TMPDIR/store/cas"
            rm -rf "$TMPDIR/hackage" "$TMPDIR/hackage-query"
            ${locked.cache}
            touch "$TMPDIR/.filled-${builtins.baseNameOf (toString locked.store)}"
          fi
        '';
      in
        if extra != {}
          then throw "haskell-nix.aihcProject': `shellFor` does not take ${lib.concatStringsSep ", " (builtins.attrNames extra)} (it takes name, buildInputs, nativeBuildInputs, shellHook and passthru)"
        else pkgs.mkShell {
          inherit name;
          nativeBuildInputs = [
            aihcWrapper
            pkgs.buildPackages.llvmPackages.bintools
            pkgs.buildPackages.llvmPackages.clang
          ] ++ lib.filter (t: t != null) [ buildTools.happy buildTools.alex buildTools.hsc2hs ]
            ++ nativeBuildInputs;
          buildInputs = config.systemLibraries ++ buildInputs;
          AIHC_HSC2HS = lib.optionalString (buildTools.hsc2hs != null) "${buildTools.hsc2hs}/bin/hsc2hs";
          shellHook = ''
            export AIHC_CACHE_HOME="''${AIHC_CACHE_HOME:-$PWD/.aihc-shell}"
            export AIHC_STORE="$AIHC_CACHE_HOME/aihc/store"
            ${fill}
          '' + shellHook;
          passthru = { inherit (locked) store; inherit aihc; } // passthru;
        };

    shell =
      let s = config.shell;
      in if s.tools != {} || s.inputsFrom != []
        then throw "haskell-nix.aihcProject': the `shell` option of an AIHC project takes only name, buildInputs, nativeBuildInputs and shellHook (not tools or inputsFrom)"
        else shellFor ({ inherit (s) buildInputs nativeBuildInputs; }
          // lib.optionalAttrs (s.name != null) { inherit (s) name; }
          // lib.optionalAttrs (s.shellHook != "") { inherit (s) shellHook; });

    packages = collect (p: p.components.exes // p.components.tests
      // lib.optionalAttrs (p.components ? library) { lib = p.components.library; });
    checks = collect (p: p.checks);
    componentApps = lib.mapAttrs (_: c: { type = "app"; program = c.exePath; })
      (collect (p: p.components.exes // p.components.tests));

    flake' = rec {
      inherit packages checks;
      apps = componentApps // { ${updateAppName} = { type = "app"; program = "${lockUpdate}/bin/${updateAppName}"; }; };
      devShells.default = shell;
      ciJobs = { inherit packages checks devShells; };
      hydraJobs = ciJobs;
    };

    project = {
      inherit hsPkgs checks shellFor flake';
      shell = guard shell;
      aihcLock = { update = lockUpdate; inherit lockFile; inherit (locked) store packages dependencies; };
      inherit aihc buildTools;
      args = config;
      inherit pkgs;
      flake = args: (project.appendModule { flake = args; }).flake';
      appendModule = m: pkgs.haskell-nix.aihcProject' (userModules ++ (if builtins.isList m then m else [m]));
      projectCross = throw "haskell-nix.aihcProject': AIHC projects have no `projectCross` (cross compilation is not supported yet).";
      buildProject = project;
    };
  in builtins.mapAttrs (_: guard) project // {
    # Laziness: `hsPkgs` stays an attribute set to look into, guarded per package.
    hsPkgs = builtins.mapAttrs (_: guard) hsPkgs;
  })

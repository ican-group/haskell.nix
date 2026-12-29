{ pkgs, stdenv, lib, haskellLib, srcOnly }:


with haskellLib;

let
  # Why `final.buildPackages.buildPackages.gitMinimal`?
  # Why not just final.buildPackages.gitMinimal?
  #
  # It turns out `git` depends on `gdb` in a round about way:
  #  git -> openssh -> libfido2 -> systemd -> python libxml -> Cython -> gdb
  # Somewhere in that chain there should perhaps be a `buildPackages` so
  # that the `gdb` that is used is not the one for debugging code in
  # the `final` (but instead the one for debugging code in
  # `final.buildPackages`).
  #
  # Using `final.buildPackages.git` causes two problems:
  #
  #   * Multiple versions of `git` (and that dependency chain
  #     to `gdb` are needed when cross compiling).
  #   * When `gdb` does not exist for `js`, so when cross
  #     compiling with ghcjs `final.buildPackages.git` fails
  #     to build at all.
  inherit (pkgs.buildPackages.buildPackages) gitMinimal;

in {
  # Within the package components, these are the attribute names of
  # nested attrsets.
  subComponentTypes = [
    "sublibs"
    "foreignlibs"
    "exes"
    "tests"
    "benchmarks"
  ];

  foldrAttrVals = f: z: attrs:
    lib.foldr f z (builtins.attrValues attrs);

  foldComponents = tys: f: z: conf:
    let
      comps = conf.components or { };
      # The comment below used to claim we ensure `comps.library` is
      # not null, but the check only looked at presence — null
      # libraries (common on exe-only pseudo-pkg entries) would still
      # be added to the fold and crash downstream consumers that
      # assume non-null (e.g. `allComponent`'s `c.buildable` filter).
      libComp = acc:
        if (comps.library or null) != null then f comps.library acc else acc;
      subComps = acc:
        lib.foldr
          (ty: acc': foldrAttrVals f acc' (comps.${ty} or { }))
          acc
          tys;
    in
    libComp (subComps z);

  getAllComponents = foldComponents subComponentTypes (c: acc: [ c ] ++ acc) [ ];

  componentPrefix = {
    sublibs = "lib";
    foreignlibs = "flib";
    exes = "exe";
    tests = "test";
    benchmarks = "bench";
  };

  # For looking up the components attribute based on the cabal component type
  prefixComponent =
    lib.listToAttrs (
      lib.mapAttrsToList (value: name: { inherit name value; })
        componentPrefix);

  applyComponents = f: config:
    let
      comps = config.components;
      applyLibrary = cname: f { cname = config.package.identifier.name; ctype = "lib"; };
      applySubComp = ctype: cname: f { inherit cname; ctype = componentPrefix.${ctype} or (throw "Missing component mapping for ${ctype}."); };
      isBuildable = comp:
        config.package.buildable # Set manually in a module (allows whole packages to be disabled)
        && comp.buildable        # Set based on `buildable` in `.cabal` files
        && comp.planned;         # Set if the component was in the `plan.json`
      buildableAttrs = lib.filterAttrs (_n: isBuildable);
      libComp = if comps.library == null || !(isBuildable comps.library)
        then {}
        else lib.mapAttrs applyLibrary (removeAttrs comps (subComponentTypes ++ [ "setup" ]));
      subComps = lib.mapAttrs
        (ctype: attrs: lib.mapAttrs (applySubComp ctype) (buildableAttrs attrs))
        (builtins.intersectAttrs (lib.genAttrs subComponentTypes (_: null)) comps);
    in subComps // libComp;

  isLibrary = componentId: componentId.ctype == "lib";
  isExe = componentId: componentId.ctype == "exe";
  isTest = componentId: componentId.ctype == "test";
  isBenchmark = componentId: componentId.ctype == "bench";
  isExecutableType = componentId:
       isExe componentId
    || isTest componentId
    || isBenchmark componentId;
  mayHaveExecutable = isExecutableType;

  # Names in `nonReinstallablePkgs` that a project pins to a version other than
  # the one shipped with the compiler.  Such overrides are silently dropped by
  # the `nonReinstallablePkgs` shadow in `config.hsPkgs`, so callers warn about
  # them rather than letting the build fail later with an opaque
  # `installed package ... is broken due to missing package X-<ver>` error
  # (see #1657).  `packages` maps a package name to its module config (or null,
  # for a shadowed entry); `compilerPackages` maps a name to the version string
  # the compiler ships.  Only packages actually pinned to a differing version
  # are returned, so a normal project yields `[]`.
  shadowedNonReinstallablePkgs = { nonReinstallablePkgs, packages, compilerPackages }:
    lib.filter (name:
         packages ? ${name}
      && packages.${name} != null
      # A `packages.<name>` record that only carries by-name overrides has
      # no `package.identifier` (see `hasPackageDefinition` in
      # modules/package.nix); reading its version would throw.
      && (packages.${name}.hasPackageDefinition or true)
      && compilerPackages ? ${name}
      && (packages.${name}.package.identifier.version or null) != null
      && packages.${name}.package.identifier.version != compilerPackages.${name}
    ) nonReinstallablePkgs;

  # The unit ids of a `plan.json`'s `extra-packages`: the configured
  # (`style: global`) units that nothing else in the plan needs.  That is,
  # units no local or inplace unit needs, directly or transitively (through
  # library, setup or build-tool dependencies), and that no other such unit
  # needs either (so not the extra packages' own dependencies).
  extraPackageUnitIds = plan-json:
    let
      plan = plan-json.install-plan;
      byId = builtins.listToAttrs (map (p: lib.nameValuePair p.id p) plan);
      unitDeps = p: p.depends or [] ++ p.exe-depends or []
        ++ lib.concatMap (c: c.depends or [] ++ c.exe-depends or [])
             (builtins.attrValues (p.components or {}));
      isGlobal = p: p.type == "configured" && (p.style or "") == "global";
      toSet = ids: builtins.listToAttrs (map (id: lib.nameValuePair id true) ids);
      reachable = toSet (map (x: x.key) (builtins.genericClosure {
        startSet = map (p: { key = p.id; })
          (lib.filter (p: p.type == "configured" && !isGlobal p) plan);
        operator = { key }: map (key: { inherit key; }) (unitDeps (byId.${key} or {}));
      }));
      unreachable = lib.filter (p: isGlobal p && !(reachable ? ${p.id})) plan;
      neededByUnreachable = toSet (lib.concatMap unitDeps unreachable);
    in map (p: p.id) (lib.filter (p: !(neededByUnreachable ? ${p.id})) unreachable);

  # Was there a reference to the package source in the `cabal.project` or `stack.yaml` file.
  # This is used to make the default `packages` list for `shellFor`.
  isLocalPackage = p: p.isLocal or false;
  isRedirectPackage = p: p.isRedirect or false;
  # A build-machine twin (`<id>:build`, lib/load-cabal-plan.nix) is the
  # build machine's copy of a package, not a package of the project: leave it
  # out of project-wide selections (coverage reports, shells, ...).
  isBuildTwinKey = n: lib.hasSuffix ":build" n;
  selectLocalPackages = lib.filterAttrs (n: p: p != null && isLocalPackage p && !isRedirectPackage p && !isBuildTwinKey n);

  # if it's a project package it has a src attribute set with an origSubDir attribute.
  # project packages are a subset of localPackages
  isProjectPackage = p: p.isProject or false;
  selectProjectPackages = lib.filterAttrs (n: p: p != null && isLocalPackage p && isProjectPackage p && !isRedirectPackage p && !isBuildTwinKey n);

  # Is this `source-repository-package` location fetched over ssh?
  # `ssh://...`, `git+ssh://...`, `ssh+git://...` (any case), or git's
  # scp-like `[user@]host:path` (see `scpLikeGitUrl`).  Those are fetched
  # with `builtins.fetchGit` (which uses the user's ssh agent) rather than
  # `fetchgit`, whose sandbox has no ssh (#1996).
  isSshGitUrl = url:
    builtins.match "(git\\+)?ssh(\\+git)?://.*" (normaliseGitUrlScheme url) != null
    || scpLikeGitUrl url != null;

  # git's scp-like `[user@]host:path` as `[ "user@" host path ]` (the
  # first is null without a user), or null for anything else.  No `://`,
  # not `file:`, and a host of more than one character (so a Windows
  # drive letter is not taken for one) or a bracketed IPv6 address.
  scpLikeGitUrl = url:
    if lib.hasInfix "://" url || lib.hasPrefix "file:" url
      then null
      else builtins.match "([^/:@]+@)?(\\[[0-9A-Za-z:.%]+]|[^/:@][^/:@]+):(.*)" url;

  # The URL `builtins.fetchGit` is given for an ssh location: the scheme
  # lower-cased (git accepts `SSH://`, `builtins.fetchGit` does not), and
  # an scp-like `[user@]host:path` written as `ssh://[user@]host/path`
  # (`builtins.fetchGit` only converts it itself when there is a user).
  # Like Nix's own conversion, a relative `path` ends up relative to `/`,
  # which is what the git forges expect; `host:~/path` keeps a path
  # relative to the home directory.
  sshGitUrl = url:
    let m = scpLikeGitUrl url;
    in if m == null
      then normaliseGitUrlScheme url
      else
        let
          user = if builtins.head m == null then "" else builtins.head m;
          host = builtins.elemAt m 1;
          path = builtins.elemAt m 2;
        in "ssh://${user}${host}${if lib.hasPrefix "/" path then "" else "/"}${path}";

  # Lower-case the scheme of a `scheme://...` URL; anything else is
  # returned unchanged.
  normaliseGitUrlScheme = url:
    let m = builtins.match "([A-Za-z][A-Za-z0-9+.-]*)(://.*)" url;
    in if m == null then url
       else lib.toLower (builtins.head m) + builtins.elemAt m 1;

  # Format a componentId as it should appear as a target on the
  # command line of the setup script.
  componentTarget = componentId:"${componentId.ctype}:${componentId.cname}";

  # Remove null or empty values from an attrset.
  optionalHooks = lib.filterAttrs (_: hook: hook != null && hook != "");

  # Avoid pkgs.callPackage for now. It does a lot of nonsense with OOP
  # style programming that we should avoid until we know we want it.

  # weakCallPackage: call a function or (importable expression)
  # with scope + args.
  #
  # weakCallPackage scope f args
  #  will call f (scope // args)
  #
  # weakCallpackage scope ./path args
  #  will call the expression at ./path with (scope // args)
  #
  weakCallPackage = scope: f: args:
    let f' = if lib.isFunction f then f else import f;
        args' = (builtins.intersectAttrs (builtins.functionArgs f') scope) // args;
    in f' args';

  # Collect all (transitive) Haskell library dependencies of a
  # component.
  ## flatLibDepends :: Component -> [Package]
  flatLibDepends = component:
    let
      makePairs = map (p: rec { key=val.name; val=p.components.library or p; });
      closure = builtins.genericClosure {
        startSet = makePairs component.depends;
        operator = {val,...}: makePairs val.config.depends;
      };
    in map ({val,...}: val) closure;


  # Extracts a selection of components from a Haskell package set.
  #
  # This can be used to filter out all test suites or benchmarks of
  # your project, so that they can be built in Hydra.
  #
  # For example:
  #
  #    tests = collectComponents "tests" (package: package.identifier.name == "mypackage") hsPkgs;
  #
  # Will result in moving:
  #   from: hsPkgs.mypackage.components.tests.unit-tests
  #     to: tests.mypackage.unit-tests
  #
  collectComponents = group: packageSel: haskellPackages:
    let packageToComponents = _name: package:
          # look for the components with this group if there are any
          let components = package.components.${group} or {};
          in {
            inherit (package.identifier) name;
            # set recurseForDerivations unless it's a derivation itself (e.g. the "library" component) or an empty set
            components =
              if lib.isDerivation components || components == {}
                then components
                else lib.recurseIntoAttrs components;
          };
        packageFilter = _name: package: (package.isHaskell or false) && packageSel package;
        filteredPkgs = lib.filterAttrs packageFilter haskellPackages;
        # at this point we can filter out packages that don't have any of the given kind of component
        packagesByComponent = lib.mapAttrsToList packageToComponents filteredPkgs;
        packagesGroupedByName = builtins.groupBy (x: x.name) packagesByComponent;
        combined =
          lib.filterAttrs (_: components: components != {}) (
            builtins.mapAttrs (_name: packages:
              builtins.foldl' (a: b: a // b) {} (map (x: x.components) packages)) packagesGroupedByName);
    in lib.recurseIntoAttrs combined;

  # Equivalent to collectComponents with (_: true) as selection function.
  # Useful for pre-filtered package-set.
  #
  # For example:
  #
  #    myHaskellPackages = selectProjectPackages hsPkgs;
  #    myTests = collectComponents' "tests" myHaskellPackages;
  collectComponents' = group: collectComponents group (_: true);

  # Extracts a selection of 'checks' from a Haskell package set.
  #
  # This can be used to collect all the test runs in your project, so that can be run in CI.
  collectChecks = packageSel: haskellPackages:
    let packageFilter = _name: package: (package.isHaskell or false) && packageSel package;
    in lib.recurseIntoAttrs (lib.filterAttrs (_: x: x != {} && x != lib.recurseIntoAttrs {}) (lib.mapAttrs (_: p: p.checks) (lib.filterAttrs packageFilter haskellPackages)));

  # Equivalent to collectChecks with (_: true) as selection function.
  # Useful for pre-filtered package-set.
  collectChecks' = collectChecks (_: true);

  # Replacement for lib.cleanSourceWith that has a subDir argument.
  inherit (import ./clean-source-with.nix { inherit lib; }) cleanSourceWith;

  # Normalize a relative path:
  #  "."            -> ""
  #  "./."          -> ""
  #  "./xyz"        -> "xyz"
  #  "../abc"       -> ERROR
  #  "abc/.."       -> ""
  #  "abc/../xyz"   -> "xyz"
  #  "abc/./xyz"    -> "abc/xyz"
  #  "abc/./../xyz" -> "xyz"
  #  "abc/.././xyz" -> "xyz"
  #  "abc/"         -> "abc/"
  normalizeRelativePath = path:
    let
      # Remove a directory for each .. part of a path.
      removeDotDots = parts: lib.reverseList (
        builtins.foldl' (a: b:
          if b == ".."
            then builtins.tail a
            else builtins.concatLists [ [b] a ]) [] parts);
      # Split the path into component parts and remove the empty ones and single dots.
      nonEmptyParts = lib.filter (x: x != "" && x != ".") (lib.splitString "/" path);
    in lib.concatStringsSep "/" (removeDotDots nonEmptyParts)
      # Keep the trailing slash if there was one.
      + (if lib.hasSuffix "/" path then "/" else "");

  # Is `path` a YAML file that an hpack `package.yaml` in the directory
  # `pkgDir` might include from outside that directory?  Matches files in
  # `pkgDir`'s ancestor directories (for instance a `../common.yaml` shared
  # by several packages through `!include` or `defaults: local:`), except
  # `package.yaml`, stack configuration (`stack.yaml`, `stack-ghc9.yaml`, ...)
  # and hidden files (`.hlint.yaml` and the like), so that editing those does
  # not rebuild every hpack package (#485).
  isHpackAncestorInclude = pkgDir: path: type:
    let name = baseNameOf path;
    in type != "directory"
      && builtins.match ".*\\.ya?ml" name != null
      && name != "package.yaml"
      && builtins.match "stack([-.].*)?\\.ya?ml" name == null
      && !lib.hasPrefix "." name
      && lib.hasPrefix (dirOf path + "/") (pkgDir + "/");

  # The `hpack` for a project's (non-null) `hpack` option (see
  # modules/project-common.nix), built with `pkgs` (the eval packages: it
  # only runs in the plan-nix step).  A derivation or store path is used as
  # it is; anything else (a version, `"latest"`, or `haskell-nix.tool`
  # arguments) is built like the project's other tools.
  hpackTool = pkgs: evalSystem: compiler-nix-name: hpack:
    if lib.isDerivation hpack || builtins.isPath hpack
        || (builtins.isString hpack && lib.hasPrefix "${builtins.storeDir}/" hpack)
      then hpack
      else pkgs.haskell-nix.tool' evalSystem compiler-nix-name "hpack" hpack;

  # Use cleanSourceWith to filter just the files needed for a particular
  # component of a package
  cleanCabalComponent = import ./clean-cabal-component.nix { inherit lib cleanSourceWith normalizeRelativePath isHpackAncestorInclude; };

  # Clean git directory based on `git ls-files --recurse-submodules`
  cleanGit = import ./clean-git.nix {
    inherit lib cleanSourceWith;
    git = gitMinimal;
    inherit (pkgs.buildPackages.buildPackages) runCommand;
  };

  # Some times it is handy to temporarily use a relative path between git
  # repos.  If the repos are individually cleaned this is not possible
  # (since the cleaned version of one repo will never include the files
  # of the other).
  #
  # `cleanGits` allows us to specify a root directory and any number of
  # sub directories containing git repos.
  #
  # See docs/user-guide/clean-git.md for details of how to use this
  # with `cabalProject`.
  cleanGits = { src, gitDirs, name ? null, caller ? "cleanGits" }:
    let
      # List of filters, one for each git directory.
      filters = builtins.map (subDir:
        (pkgs.haskell-nix.haskellLib.cleanGit {
          src = pkgs.haskell-nix.haskellLib.cleanSourceWith {
            inherit src subDir;
          };
        }).filter) gitDirs;
    in pkgs.haskell-nix.haskellLib.cleanSourceWith {
      inherit src name caller;
      # Keep files that match any of the filters
      filter = path: type: pkgs.lib.any (f: f path type) filters;
    };

  # Check a test component
  check = import ./check.nix {
    inherit stdenv lib haskellLib;
    inherit (pkgs) pkgsBuildBuild;
    # Every check for a host matching `emulatorNativeBuilderCheck` is
    # pinned -- see `overlays/haskell.nix`.
    emulatorSystemFeatures = pkgs.haskell-nix.emulatorSystemFeatures or [];
    emulatorNativeBuilderCheck = pkgs.haskell-nix.emulatorNativeBuilderCheck or (_: false);
  };

  # The same pin for a hand-written derivation that runs a host-platform exe
  # through its component's `testWrapper` itself, rather than via `check`
  # (e.g. test/cabal-simple-prof's `run`).  Merge into its attrs.
  emulatorRunAttrs =
    let features = pkgs.haskell-nix.emulatorSystemFeatures or [];
    in lib.optionalAttrs (features != []
        && (pkgs.haskell-nix.emulatorNativeBuilderCheck or (_: false)) stdenv.hostPlatform) {
      requiredSystemFeatures = features;
    };

  # Add bash, zsh and fish completion scripts to an exe component built with
  # optparse-applicative: haskell.nix's counterpart of nixpkgs'
  # `haskell.lib.compose.generateOptparseApplicativeCompletions`, and like it
  # installed with `installShellCompletion`.  The
  # `generateOptparseApplicativeCompletions` component option applies it to
  # `hsPkgs.<pkg>.components.exes.<exe>` itself.
  #
  # The scripts are made by a separate derivation that links to `drv`'s
  # output, so the exe is not rebuilt and this works the same for both
  # builders.  Every top-level entry of `drv` except `share` is one symlink
  # (a v2 slice's `store/` stays a single link, and composing the result as
  # a slice still finds it).  It keeps `drv`'s passthru (with `exePath`
  # pointing into the new output, and `withoutCompletions` giving back
  # `drv`); `override` and v1's `profiled`/`dwarf` give results with
  # completions too, `overrideAttrs` changes only this derivation.
  #
  # The exe has to run on the build machine: natively, or through the
  # component's emulator (`testWrapper`) when cross compiling.  When neither
  # is possible (and for Windows, JavaScript and WebAssembly hosts, which have
  # no use for shell completions) `drv` is returned as it is.
  addOptparseApplicativeCompletions = drv:
    let
      inherit (drv) exeName;
      inherit (stdenv) hostPlatform;
      native = stdenv.buildPlatform.canExecute hostPlatform;
      testWrapper = drv.config.testWrapper or [];
      emulated = !native && testWrapper != []
        && !(hostPlatform.isWindows || hostPlatform.isGhcjs || hostPlatform.isWasm);
      # `timeout`: an exe that does not use optparse-applicative may ignore
      # the flag and keep running (a server, say).
      run = flag: lib.concatStringsSep " " (
        [ "timeout" "300" ] ++ lib.optionals emulated testWrapper
        ++ [ ''"$exe"'' flag ''"$exe"'' "< /dev/null" ]);
      isV1 = !(drv.passthru.isSlice or false);
      withCompletions = pkgs.buildPackages.runCommand drv.name
        (haskellLib.emulatorRunAttrs // {
          nativeBuildInputs = [
            (pkgs.buildPackages.lndir or pkgs.buildPackages.xorg.lndir)
            pkgs.buildPackages.installShellFiles
          ];
          passthru = (drv.passthru or {}) // {
            exePath = withCompletions + "/bin/${exeName}";
            withoutCompletions = drv;
          } // lib.optionalAttrs isV1 (
            lib.mapAttrs (_: haskellLib.addOptparseApplicativeCompletions)
              (lib.filterAttrs (n: _: lib.elem n [ "profiled" "dwarf" ]) (drv.passthru or {})));
          # `drv`'s `platforms` name its host, which is not where this runs.
          meta = removeAttrs (drv.meta or {}) [ "platforms" "badPlatforms" ];
        }) ''
          mkdir -p $out/share
          for e in ${drv}/* ${drv}/.[!.]*; do
            [ -e "$e" ] || [ -L "$e" ] || continue
            [ "$(basename "$e")" = share ] || ln -s "$e" $out/
          done
          if [ -d ${drv}/share ]; then
            lndir -silent ${drv}/share $out/share
          fi
          exe=$out/bin/${exeName}
          ${run "--bash-completion-script"} > ${exeName}.bash
          ${run "--zsh-completion-script"} > ${exeName}.zsh
          ${run "--fish-completion-script"} > ${exeName}.fish
          # optparse-applicative's bash script ends `complete ... <exe>`.
          grep -qE '^complete .* ${lib.escapeRegex exeName}$' ${exeName}.bash || {
            echo "${exeName} --bash-completion-script did not print a completion script (does it use optparse-applicative?)" >&2
            exit 1
          }
          installShellCompletion --cmd ${exeName} \
            --bash ${exeName}.bash --zsh ${exeName}.zsh --fish ${exeName}.fish
        '';
      result = withCompletions
        // lib.optionalAttrs (drv ? store) { inherit (drv) store; }
        // lib.optionalAttrs (drv ? override) {
          override = args: haskellLib.addOptparseApplicativeCompletions (drv.override args);
        };
    in if native || emulated then result else drv;

  # Do coverage of a package
  coverageReport = import ./cover.nix {
    inherit stdenv lib haskellLib pkgs;
  };

  # Do coverage of a project
  projectCoverageReport = import ./cover-project.nix {
    inherit stdenv lib haskellLib pkgs;
  };

  # Combined haddock docs for the libraries of a project's own packages
  projectHaddock = import ./project-haddock.nix {
    inherit stdenv lib haskellLib pkgs;
  };

  # Use `isCrossHost` to identify when we are cross compiling and
  # the code we are producing will not run on the build system
  # without an emulator.
  # In most cases we do not want to treat musl as a cross compiler.
  # For instance when building ghc we want to include ghci.
  isCrossHost = stdenv.hostPlatform != stdenv.buildPlatform
    && !(stdenv.buildPlatform.isLinux && stdenv.hostPlatform.isMusl && stdenv.buildPlatform.linuxArch == stdenv.hostPlatform.linuxArch);
  # This is the same as isCrossHost but for use when building ghc itself
  isCrossTarget = stdenv.targetPlatform != stdenv.hostPlatform
    && !(stdenv.hostPlatform.isLinux && stdenv.targetPlatform.isMusl && stdenv.hostPlatform.linuxArch == stdenv.targetPlatform.linuxArch);
  # Native musl build-host-target combo.  The build platform must be
  # Linux: `linuxArch` is defined for any OS (aarch64-darwin is "arm64"
  # too), but a darwin build machine cannot run the musl binaries, so
  # same-arch darwin->linux-musl is a real cross compile, not native.
  isNativeMusl = stdenv.buildPlatform.isLinux
    && stdenv.targetPlatform.isMusl
    && stdenv.buildPlatform.linuxArch == stdenv.hostPlatform.linuxArch
    && stdenv.hostPlatform.linuxArch == stdenv.targetPlatform.linuxArch;

  # Where the musl libstdc++ and libgcc_s are.  TH code that depends on C++ (for
  # instance through the double-conversion package) needs this on
  # `LD_LIBRARY_PATH` when ghc loads it on musl.
  muslGccLibraryPath = "${pkgs.buildPackages.gcc-unwrapped.lib}/${stdenv.hostPlatform.config}/lib";

  # `makeWrapper` arguments (shell wrapper, for `--run`) that give ghc a 64 MB
  # allocation area (`+RTS -A64m -RTS`) whenever it compiles modules in
  # parallel: `-j`, `-jN` with N > 1, or cabal's `-jsem`.  With `-jN` every
  # minor GC stops all N capabilities, and the small default nursery makes
  # those GCs very frequent; a large one cut JuicyPixels' `-O1 -j4` build by
  # 22% (aarch64-darwin) and 30% (x86_64-linux).  The cost is 64 MB of
  # resident memory per capability.
  #
  # It goes in the wrapper rather than in `ghc-options` because those reach
  # cabal's configure flags and so the UnitId hash; RTS flags change neither
  # the UnitId nor ghc's output.  ghc is linked with `-rtsopts=all`, so it
  # accepts them on the command line.  They come before the caller's
  # arguments, so an explicit `+RTS -A… -RTS` from the caller still wins.
  # Invocations without `-j` (`--info`, `--numeric-version`, one-shot `-c`,
  # `-j1`) are passed through unchanged.
  #
  # Cabal (`runGHCWithResponseFile`, for GHC >= 9.4) hands ghc its arguments,
  # `-jN` included, as `@<file>`, one argument per line, so `@` arguments are
  # read as well.  The snippet is one line with no single quote, as it is
  # passed to makeWrapper in single quotes.
  ghcParallelRtsWrapperArgs =
    let snippet = lib.concatStrings [
      "hsnixGhcRts=; "
      ''hsnixGhcJ() { case "$1" in -j|-j[2-9]|-j[1-9][0-9]*|-jsem) hsnixGhcRts="+RTS -A64m -RTS";; esac; }; ''
      ''for a in "$@"; do hsnixGhcJ "$a"; ''
      ''case "$a" in @*) [ -r "''${a#@}" ] && while IFS= read -r l; do hsnixGhcJ "$l"; done < "''${a#@}";; esac; ''
      ''[ -z "$hsnixGhcRts" ] || break; done''
    ];
    in "--run '${snippet}' --add-flags '$hsnixGhcRts'";

  # Takes a version number, module or list of modules (for cabalProject)
  # and converts it to an list of project modules.  This allows
  # the use of "1.0.0.0" or { version = "1.0.0.0"; ... }
  versionOrModToMods = versionOrMod:
    if lib.isString versionOrMod
      then [{ version = versionOrMod; }]
    else if lib.isList versionOrMod
      then versionOrMod
    else [versionOrMod];

  # Find the resolver in the stack.yaml file and fetch it if a sha256 value is provided
  fetchResolver = import ./fetch-resolver.nix {
    inherit (pkgs.buildPackages) pkgs;
    inherit stackLockHashes;
  };

  # `{ "<url>" = "<sha256>"; }` for the archives and snapshots a project's
  # `stack.yaml.lock` records (see stack-lock.nix).
  stackLockHashes = import ./stack-lock.nix { inherit lib; };

  inherit (import ./cabal-project-parser.nix {
    inherit pkgs;
  }) parseIndexState parseSourceRepositoryPackages parseRepositories parseSourceRepositoryPackageBlock parseRepositoryBlock
    noIndexRepoName;


  cabalToNixpkgsLicense = import ./spdx/cabal.nix pkgs;

  # Every direct Hackage tarball URL — of the form
  #   https://hackage.haskell.org/package/NAME-VER/NAME-VER.tar.gz
  # — occurring in `text`, parsed to `{ url; name; version; }` (unique, in
  # first-seen order).  Shared by `modules/replace-hackage-tarball-urls.nix`
  # (URL rewrite + build `src` overrides) and the stable-haskell overlay's
  # boot-package dump synthesis, which both need the same (name, version) set.
  hackageTarballUrls = text:
    let
      urlRe = "https://hackage[.]haskell[.]org/package/[^/[:space:]]+/[^/[:space:]]+[.]tar[.]gz";
      urls = lib.unique (builtins.concatMap
        (x: if builtins.isList x then x else [])
        (builtins.split "(${urlRe})" text));
    in map (url:
         let m = builtins.match
           "https://hackage[.]haskell[.]org/package/[^/]+/(.+)-([0-9][0-9.]*)[.]tar[.]gz" url;
         in { inherit url; name = builtins.elemAt m 0; version = builtins.elemAt m 1; })
       urls;

  # The stable-haskell fork stage a plan.json unit belongs to ("build" =
  # runs on the build machine: setup scopes, build tools; "host" = the
  # artifacts' platform).  make-install-plan strips the fork's
  # `host:`/`build:` id qualifiers (haskell.nix keys everything by the
  # bare id), which loses the stage as an explicit field — but it
  # survives in two places on configured units:
  #   * the staged `--prefix=./dist-newstyle/store/<stage>/<platform>`
  #     configure-arg (every configured unit);
  #   * the `dist-dir` (`./dist-newstyle/build/<stage>/<platform>/...`,
  #     local/inplace units only).
  # Both are relative to where plan-to-nix ran, so for a project in a
  # subdirectory they carry it first (`./test/cabal-22/dist-newstyle/...`,
  # every test project); match any leading path.  Anchoring on
  # `./dist-newstyle` sent every unit of such a plan to "host", which merged
  # the two stages' configure-args in the slice project and let a Host
  # `shared: True` reach the Build-stage tools.
  # Pre-existing units carry neither; callers treat them per context
  # (in a two-stage plan they are all build-stage — the target db is
  # empty).  Defaults to "host": mainline plans are single-stage.
  # The explicit `stage` (stable-haskell/merge cabal, nix-tools-sh's
  # make-install-plan) or `machine` (haskell/cabal#12356) field wins: the
  # 3.19 merge plans carry neither marker below, which put every unit in
  # "host" and let a BUILD twin own a shared id first-wins (aarch64
  # `resourcet` composed the native `primitive`).  Same order as
  # comp-v2-builder's `planStage`.
  planUnitStage = p:
    let
      fromField =
        let s = p.stage or p.machine or null;
        in if s == "host" || s == "build" then s else null;
      fromArgs =
        let ms = builtins.concatMap (a:
              let m = builtins.match "--prefix=(.*/)?dist-newstyle/store/([a-z]+)/.*" (toString a);
              in if m == null then [] else [ (builtins.elemAt m 1) ])
              (p.configure-args or []);
        in if ms == [] then null else builtins.head ms;
      fromDist =
        let m = builtins.match "(.*/)?dist-newstyle/build/([a-z]+)/.*" (p.dist-dir or "");
        in if m == null then null else builtins.elemAt m 1;
    in if fromField != null then fromField
       else if fromArgs != null then fromArgs
       else if fromDist != null then fromDist
       else "host";

  # This function is like
  #   `src + (if subDir == "" then "" else "/" + subDir)`
  # however when `includeSiblings` is set it maintains
  # `src.origSrc` if there is one and instead adds to
  # `src.origSubDir`.  It uses `cleanSourceWith` when possible
  # to keep `cleanSourceWith` support in the result.
  appendSubDir = { src, subDir, includeSiblings ? false }:
    if subDir == ""
      then src
      else
        haskellLib.cleanSourceWith {
          inherit src subDir includeSiblings;
        };

  # Whether a package source holds a `configure.ac` (or `configure.in`) but
  # no `configure`, so `build-type: Configure` needs `autoreconf` to make one
  # (the default of `package.autoreconf`, #778).  A Hackage sdist always
  # ships `configure`; a git checkout usually does not.
  #
  # This reads the source at eval time, so it only looks at sources that are
  # there without building or fetching anything: local paths and store paths
  # (`builtins.fetchGit` and `inputMap` sources included).  For a source
  # that is a derivation's output -- a `fetchgit` (making the plan fetched
  # only its eval-platform twin), or the configured GHC source the
  # stable-haskell boot packages come from -- it is `false`, and
  # `package.autoreconf` has to be set by hand.
  #
  # A file only counts if the source's `cleanSourceWith` filter keeps it, so
  # an untracked `configure` that `cleanGit` leaves out does not count.  A
  # source with its own `filterPath` (such as the identity one
  # `source-repository-package`s use) keeps its whole tree whatever the
  # filter says, so its filter is not applied.
  sourceNeedsAutoreconf = src:
    let
      root = src.origSrc or src;
      dir = src.origSrcSubDir or (toString root + (src.origSubDir or ""));
      readable =
        lib.all (c: c == { path = true; }) (builtins.attrValues (builtins.getContext dir));
      filtered = src ? filter && !(root ? filterPath);
      fileType = path:
        if builtins ? readFileType then builtins.readFileType path else "regular";
      has = name:
        let path = "${dir}/${name}";
        in builtins.pathExists path
          && (if filtered then src.filter path (fileType path) else true);
    in readable && !(has "configure") && (has "configure.ac" || has "configure.in");

  # Givin a `src` split it into a `root` path (based on `src.origSrc` if
  # present) and `subDir` (based on `src.origSubDir).  The
  # `root` will still use the `filter` of `src` if there was one.
  rootAndSubDir = src: rec {
    subDir = src.origSubDir or "";
    root =
      if subDir == ""
        then src # if there was no subdir use the original src
        else
          # Use `cleanSourceWith` to make sure the `filter` is still used
          if src ? origSrc && src ? filter
            then haskellLib.cleanSourceWith {
              name = src.name or "source" + "-root";
              src = src.origSrc;
              # Not passing src.origSubDir so that the result points `origSrc`
              inherit (src) filter;
            }
            else src.origSrc or src;  # If there is a subDir and origSrc (but no filter) use origSrc
  };

  # Run evalModules passing the project function argument (m) as a module along with
  # the a projectType module (../modules/cabal-project.nix or ../modules/stack-project.nix).
  # The resulting config is then passed to the project function's implementation.
  evalProjectModule = projectType: m: f:
    let
      evaluated = lib.evalModules {
        modules = (if builtins.isList m then m else [m]) ++ [
          # Include ../modules/cabal-project.nix or ../modules/stack-project.nix
          (import ../modules/project-common.nix)
          (import projectType)
          # Pass the pkgs and the buildProject to the modules
          ({ config, lib, ... }: {
            _module.args = {
              inherit pkgs;
              # to make it easy to depends on build packages in, eg., shell definition:
              inherit (project) buildProject;
            };
            inherit (project) hsPkgs;
          })
        ];
      };
      project = f evaluated;
    in import ./check-org-move.nix { inherit lib; } {
      inherit (evaluated.config) src;
      silence = evaluated.config.silenceOrgMoveWarning;
    } project;

  # Converts from a `compoent.depends` value to a library derivation.
  # In the case of sublibs the `depends` value should already be the derivation.
  dependToLib = d:
    # Do not simplify this to `d.components.library or d`, as that
    # would silently drop the dependency when `.library` is missing
    # (which happens when the package is unplanned but has overrides).
    # A package value carries its `identifier` (see hspkg-builder.nix), so
    # when the library component is absent we can throw a message naming the
    # dependency instead of the opaque `attribute 'library' missing` error
    # (see #1379).  Checking `d.components ? library` adds no strictness: the
    # non-error path already forces `d.components` to read `.library`.
    if d ? components
    then if d.components ? library
         then if d ? instantiations
              then d.components.library.override { inherit (d) instantiations; }
              else d.components.library
         else throw (unplannedLibraryMessage (d.identifier.name or null))
    else d;

  # The error for a dependency whose package has no library component (#1379).
  # `applyComponents` omits the library when the package is not in the plan,
  # but also when it is not buildable or not individually planned, so the
  # message lists every cause.  Shared by `dependToLib` (v1) and the v2
  # builder's dependency-slice lookup.
  unplannedLibraryMessage = name:
    let pkg = if name == null then "<name>" else name;
    in "haskell.nix: the library of package '${if name == null then "<unknown>" else name}'"
      + " is not available. Either the package has no library at all (for"
      + " example it only has executables), it is not in the install plan"
      + " (often because it was given overrides via `modules` /"
      + " `packages.${pkg}` without being a dependency of the project),"
      + " its library is not buildable (`packages.${pkg}.package.buildable`"
      + " or `buildable: False` in the .cabal file), or the library was not"
      + " planned (`packages.${pkg}.components.library.planned` is false)."
      + " Make sure the project depends on it and that its library is"
      + " buildable, or remove the override.";

  projectOverlays = import ./project-overlays.nix {
    inherit lib haskellLib;
  };

  # Use by `prefixFlake` to add a prefix to every attribute
  prefixAttrs = prefix: x:
    __listToAttrs (map (n:{
      name = prefix + n;
      value = x.${n};
    }) (__attrNames x));

  # Used by `combineFlakes` to add the prefix to each flake
  prefixFlake = prefix: sep: flake:
    if prefix == "default"
      then flake
      else
        __mapAttrs (_: prefixAttrs (prefix + sep)) flake //
        lib.optionalAttrs (flake ? devShell) {
          # We can't add the prefix to this
          inherit (flake) devShell;
        } // lib.optionalAttrs (flake ? devShells) {
          devShells = __listToAttrs (map (n: {
            # We don't want ":default" on the end of the non
            # default dev shells
            name = if n == "default"
              then prefix
              else prefix + sep + n;
            value = flake.devShells.${n};
          }) (__attrNames flake.devShells));
        } // lib.optionalAttrs (flake ? hydraJobs) {
          hydraJobs.${lib.removeSuffix ":" prefix} = flake.hydraJobs;
        } // lib.optionalAttrs (flake ? ciJobs) {
          ciJobs.${lib.removeSuffix ":" prefix} = flake.ciJobs;
        };

  # Used by `combineFlakes` to combine flakes together
  addFlakes = a: b:
    __listToAttrs (map (name: {
      inherit name;
      value =
        # This favours the first item (`a`) in the case of duplicates
        # so that `combineFlakes` will use the first flake in the
        # list for `devShell`.
        if name == "devShell"
          then a.devShell or b.devShell # `devShell` is a derivation
        else
          (b.${name} or {}) // (a.${name} or {});
    }) (__attrNames (a // b)));

  # This function can combine a list of flakes allong with
  # suitable prefix values into a single flake.
  # Since thre is no way to add a prefix to `devShell`, the first
  # one in the list will be used.
  combineFlakes = sep: prefixAndFlakes: builtins.foldl' addFlakes {}
    (lib.mapAttrsToList (prefix: flake: prefixFlake prefix sep flake) prefixAndFlakes);

  # Make the CI jobs for running code coverage.
  # `project` is the base project without code coverage enabled.
  # `packages` is a selector function that indicates what packages
  # we should run code coverage on (pass haskellLib.selectProjectPackages
  # to run it on the packages).
  # `coverageProjectModule` is applied to `project` and is useful for
  # modifying the project settings when running code coverage (just
  # pass `{}` if you do not need to modify anything).
  # The packages selected by `packages` get coverage:
  #
  #  * `builderVersion = 1`: their `doCoverage` flag is set.  To leave one
  #    out, give it a plain definition in `coverageProjectModule`
  #    (`modules = [{ packages.foo.doCoverage = false; }]`); a `mkDefault`
  #    is not enough (see below).
  #  * `builderVersion = 2`: the `doCoverage` flag alone is ignored
  #    (coverage has to be in the plan), so they get
  #    `package <name>\n  coverage: True` in `cabalProjectLocal` instead,
  #    and `doCoverage` follows from the plan.  To leave one out, add
  #    `package foo\n  coverage: False` to `cabalProjectLocal` in
  #    `coverageProjectModule` (it comes after these stanzas, so it wins),
  #    or narrow the `packages` selector.  Setting `doCoverage = false`
  #    there conflicts with the plan's `true`.
  #
  # Whether it is v2 is read from the coverage project itself, so a
  # `coverageProjectModule` that changes `builderVersion` is honoured.
  #
  # The compiler's boot packages are always left out, even when `packages`
  # selects them.  A stable-haskell `-target` cross compiler (ghc914-sh for
  # a cross target) ships no boot libraries, so the project builds them
  # from source as local packages, and `selectProjectPackages` then picks
  # them up.  Coverage on them is not what anyone asks for here, and on
  # `ghc-internal` it panics GHC.
  projectCoverageCiJobs = project: packages: coverageProjectModule:
    let
      bootPackageNames = project.args.stableHaskellBootPackageNames or [];
      selected = project: lib.filterAttrs
        (_: p: !(builtins.elem (p.identifier.name or "") bootPackageNames))
        (packages project.hsPkgs);
      packageNames = project: builtins.attrNames (selected project);
      # cabal package names (v2's `hsPkgs` is keyed by plan id, and a plan
      # id can change once coverage is in the plan).
      cabalPackageNames = lib.unique (map (p: p.identifier.name)
        (builtins.attrValues (selected project)));
      coverageProject = project.appendModule [
        coverageProjectModule
        ({ config, options, ... }: let isV2 = config.builderVersion == 2; in {
          # `mkIf` rather than `optionalAttrs` on `isV2`: the module's shape
          # must not depend on `builderVersion`, or evaluating it recurses.
          # An explicit `config`, so the `options ? cabalProjectLocal` test
          # below does not decide the module's top-level keys.
          config = {
            modules = lib.mkIf (!isV2) [{
              # `mkOverride 900`: above `mkDefault`, because
              # `modules/plan.nix` passes the global `doCoverage = false`
              # down to every package as a `mkDefault` and two `mkDefault`s
              # conflict; below a plain definition, which therefore turns
              # it off.
              packages = lib.genAttrs (packageNames project)
                (_: { doCoverage = lib.mkOverride 900 true; });
            }];
          } // lib.optionalAttrs (options ? cabalProjectLocal) {
            # Only cabal projects have `cabalProjectLocal` (stack projects
            # are always v1), and defining an undeclared option is an error
            # even under a false `mkIf`.
            # `mkOrder 700`: after what haskell.nix itself puts first
            # (`mkBefore`) and before `coverageProjectModule`'s own text, so
            # a `coverage: False` there wins.
            cabalProjectLocal = lib.mkIf isV2 (lib.mkOrder 700 (lib.concatMapStrings
              (n: "\npackage ${n}\n  coverage: True\n") cabalPackageNames));
          };
        })
      ];
    in
      builtins.listToAttrs (lib.concatMap (packageName: [{
        name = packageName;
        value = coverageProject.hsPkgs.${packageName}.coverageReport;
      }]) (packageNames coverageProject));

  # The sub-libraries `mkFlake` leaves out of `ciJobs` (#2028), as component
  # ids: those only components that are not built depend on, e.g. a private
  # library used just by test suites when the plan disables them
  # (`configureArgs = "--disable-tests"`), or ones made non-buildable.
  # cabal still plans such a sub-library, but nothing built uses it.  One
  # that nothing depends on is kept, since it may be a public sub-library
  # (part of the package's API, which `plan.json` cannot tell apart from a
  # private one), as is one a built component uses.  `packages` is the
  # flake's packages, keyed by component id; a component in it is built,
  # unless it is itself left out.  The dependencies come from the packages'
  # `componentDependNames`.
  #
  # When any dependencies are unknown, nothing is left out: that is when a
  # built component has no entry (e.g. a stack project, which has no
  # `componentDependNames`).
  subLibrariesOnlyForUnbuilt = haskellPackages: packages:
    let
      allDependNames = map (p: p.componentDependNames or {})
        (lib.attrValues haskellPackages);
      # The union over all units: every unit of a package, and a two-stage
      # plan's build-machine twin, can only add dependencies, so they can
      # only keep more sub-libraries.
      dependNames = lib.zipAttrsWith (_: lib.concatLists) allDependNames;
      isComponentId = id:
        builtins.match "[^:]+:(lib|flib|exe|test|bench):[^:]+" id != null;
      unknown = lib.any (id: isComponentId id && !(dependNames ? ${id}))
        (lib.attrNames packages);
      # `pkg:sublib` names the component `pkg:lib:sublib`; a bare `pkg` (or
      # `pkg:pkg`) is the main library, which is never left out.
      subLibId = dep:
        let m = builtins.match "([^:]+):([^:]+)" dep;
        in if m == null || lib.head m == lib.elemAt m 1 then null
          else "${lib.head m}:lib:${lib.elemAt m 1}";
      # The sub-libraries to leave out, given those already left out
      # (`skip`), which count as unbuilt: a sub-library only another left
      # out one uses is left out too.  Leaving one out never brings one back
      # (built components only lose dependants), so iterating from nothing
      # reaches the fixed point.
      step = skip:
        let
          built = id: packages ? ${id} && !(skip ? ${id});
          depsOf = pred: lib.concatLists
            (lib.attrValues (lib.filterAttrs (id: _: pred id) dependNames));
          usedByBuilt = lib.genAttrs (depsOf built) (_: null);
        in lib.genAttrs (lib.filter (id: id != null && packages ? ${id})
          (map subLibId (lib.filter (dep: !(usedByBuilt ? ${dep}))
            (depsOf (id: !built id))))) (_: null);
      fixpoint = skip:
        let next = step skip;
        in if lib.attrNames next == lib.attrNames skip then skip else fixpoint next;
    in if unknown then [] else lib.attrNames (fixpoint {});

  # Flake package names that are flat and match the cabal component names.
  mkFlakePackages =
    foldrAttrVals
      (package: acc:
        foldComponents
          subComponentTypes
          (component: a: a // {
            ${component.passthru.identifier.component-id} = component;
          })
          acc
          package)
      { };

  # Flake haddock documentation, keyed by component name like `mkFlakePackages`.
  # Only library/test components with `doHaddock` enabled expose a `doc` output
  # (see `builder/comp-builder.nix`), so guarding on `component ? doc` selects
  # exactly those and skips exes, benchmarks and haddock-disabled components —
  # no null or broken jobs (see #1932).  v2 slices (`builderVersion = 2`)
  # differ: every library has a `doc` attr, which throws unless the plan built
  # it with documentation, and `docEnabled` says which.
  mkFlakeHaddock =
    foldrAttrVals
      (package: acc:
        foldComponents
          subComponentTypes
          (component: a:
            if component ? doc && (component.docEnabled or true)
              then a // { ${component.passthru.identifier.component-id} = component.doc; }
              else a)
          acc
          package)
      { };

  # A flake `apps` entry that runs an executable component.
  mkFlakeApp = component: {
    type = "app";
    program = component.exePath;
    inherit (component) meta;
  };

  # Flake package names that are flat and match the cabal component names.
  mkFlakeApps =
    foldrAttrVals
      (package: acc:
        foldComponents
          [ "exes" "tests" "benchmarks" ]
          (component: a: a // {
            ${component.passthru.identifier.component-id} = mkFlakeApp component;
          })
          acc
          package)
      { };

  # The packages in `haskellPackages` whose source is the project directory
  # itself (the one holding `cabal.project` or `stack.yaml`), as opposed to
  # a subdirectory of it.  Those are what a bare `cabal build` or
  # `cabal run` acts on when run in the project directory.
  # Project package sources are made with `appendSubDir` from the project
  # `src`, so they keep its `origSrc` and add their own path to
  # `origSubDir`; comparing the two finds them without reading any files.
  projectRootPackages = projectSrc: haskellPackages:
    let
      srcDir = src: toString (src.origSrc or src) + (src.origSubDir or "");
      rootDir = srcDir projectSrc;
    in lib.filterAttrs (_: p: (p.src or null) != null && srcDir p.src == rootDir)
      haskellPackages;

  # The components to use for the flake's `packages.default` and
  # `apps.default`.  Like bare `cabal build` and `cabal run`, they come from
  # the package in the project directory, and only when there is exactly
  # one.  `app` is that package's executable, when it has exactly one.
  # `package` is that same executable, or else the package's library (a
  # flake package is a single component, while `cabal build` builds all of
  # the package's).  Each is `null` when there is no single obvious choice.
  defaultFlakeComponents = projectSrc: haskellPackages:
    let
      roots = lib.optionals (projectSrc != null)
        (lib.attrValues (projectRootPackages projectSrc haskellPackages));
      # `hsPkgs` from a `plan.json` has an entry per unit, each holding just
      # that unit's components (the library in one, each executable in
      # another), so gather them up by package name.  The executables are
      # listed, not merged by name: two entries holding the same one (with
      # a custom `selectPackages`) mean there is no single choice.
      names = lib.unique (map (p: p.identifier.name) roots);
      exes = lib.concatMap (p: lib.attrValues (p.components.exes or {})) roots;
      libs = lib.filter (l: l != null) (map (p: p.components.library or null) roots);
      exe = if lib.length exes == 1 then lib.head exes else null;
    in if lib.length names != 1
      then { package = null; app = null; }
      else {
        app = exe;
        package = if exe != null then exe
          else if libs != [] then lib.head libs
          else null;
      };

  # Flatten the result of collectChecks or collectChecks' for use in flake `checks`
  mkFlakeChecks = allChecks:
    foldrAttrVals
      (package: acc:
        foldrAttrVals
          (check: a: a // {
            ${check.passthru.identifier.component-id} = check;
          })
          acc
          package)
      { }
      (removeRecurseForDerivations allChecks);

  removeRecurseForDerivations = x:
    let clean = builtins.removeAttrs x ["recurseForDerivations"];
    in
      if x.recurseForDerivations or false
        then builtins.mapAttrs (_: removeRecurseForDerivations) clean
        else clean;

  mkFlakeCiJobs = project: {
          packages
        , checks
        , coverage
        , devShells
        , checkedProject
        , haddock ? {}
    }: {
      # Run all the tests and code coverage
      checks = removeRecurseForDerivations checks;
      inherit
        coverage
        # Make sure all the packages build
        packages
        # Build and cache any tools in the `devShells`
        devShells;
      # Build tools and cache tools needed for the project
      inherit (project) roots;
    }
    # Make sure the haddock documentation builds (only when requested, so
    # projects that do not opt in keep exactly the same jobs)
    // lib.optionalAttrs (haddock != {}) {
      inherit haddock;
    }
    # Build the plan-nix and check it if materialized
    // lib.optionalAttrs (checkedProject ? plan-nix) {
      inherit (checkedProject) plan-nix;
    }
    # Build the stack-nix and check it if materialized
    // lib.optionalAttrs (checkedProject ? stack-nix) {
      inherit (checkedProject) stack-nix;
    };

  mkFlake = project: {
          selectPackages ? haskellLib.selectProjectPackages
        , haskellPackages ? selectPackages project.hsPkgs
        , packages ? mkFlakePackages haskellPackages
        , apps ? mkFlakeApps haskellPackages
        , checks ? mkFlakeChecks (collectChecks' haskellPackages)
        , coverage ? {}
        # Set `doHaddock = true` to also build the haddock documentation of the
        # project components in CI so broken docs are caught (#1932).
        , doHaddock ? false
        , haddock ? lib.optionalAttrs doHaddock (mkFlakeHaddock haskellPackages)
        , devShell ? project.shell
        , devShells ? { default = devShell; }
        , checkedProject ? project.appendModule { checkMaterialization = true; }
        # Component ids left out of `ciJobs` (but kept in `packages`): by
        # default the sub-libraries only unbuilt components use, see
        # `subLibrariesOnlyForUnbuilt` (also when `null`, as the project's
        # `flake.ciSkip` option passes by default).  Pass `[]` to build them
        # in CI too.
        , ciSkip ? null
        , ciJobs ? let
            skip = if ciSkip == null
              then subLibrariesOnlyForUnbuilt haskellPackages packages
              else ciSkip;
          in mkFlakeCiJobs project {
            inherit checks coverage devShells checkedProject;
            packages = removeAttrs packages skip;
            haddock = removeAttrs haddock skip;
          }
        , hydraJobs ? ciJobs
        # The component for `packages.default` (`nix build`) and
        # `apps.default` (`nix run`).  By default these come from the
        # package in the project directory (see `defaultFlakeComponents`);
        # pass `null` to leave either out, or `doDefaults = false` for both.
        # A `default` already in `packages` or `apps` is kept.
        , doDefaults ? true
        , defaultComponents ?
            if doDefaults
              then defaultFlakeComponents (project.args.src or null) haskellPackages
              else { package = null; app = null; }
        , defaultPackage ? defaultComponents.package
        , defaultApp ? defaultComponents.app
      }: {
          # Used by:
          #   `nix build .#pkg-name:lib:pkg-name`
          #   `nix build .#pkg-name:lib:sublib-name`
          #   `nix build .#pkg-name:exe:exe-name`
          #   `nix build .#pkg-name:test:test-name`
          #   `nix build`
          packages = lib.optionalAttrs (defaultPackage != null) { default = defaultPackage; }
            // packages;
          #   `nix run .#pkg-name:exe:exe-name`
          #   `nix run .#pkg-name:test:test-name`
          #   `nix run`
          apps = lib.optionalAttrs (defaultApp != null) { default = mkFlakeApp defaultApp; }
            // apps;
      inherit
          # Used by:
          #   `nix flake check`
          checks
          # Used by hydra.
          hydraJobs
          # Like `hydraJobs` but with `${system}` first so that it the IFDs will not have
          # to run for systems we are not testing (placement of `${system}` is done
          # by `flake-utils.eachSystem` and it treats `hydraJobs` differently from
          # the other flake attributes).
          # See https://github.com/numtide/flake-utils/blob/04c1b180862888302ddfb2e3ad9eaa63afc60cf8/default.nix#L131-L134
          ciJobs
          # Used by:
          #   `nix develop`
          devShells;
      };

  # Adapt a standard project shell (`project.shell` or `haskell-nix.shellFor`)
  # into a devshell module (https://github.com/numtide/devshell)
  # that should provide the same environnement.
  devshellFor = shell: {
    packages = lib.filter lib.isDerivation (shell.nativeBuildInputs
    # devshell does not use pkgs.mkShell / pkgs.stdenv.mkDerivation,
    # so we need to explicit required dependencies which
    # are provided implicitely by stdenv when using the normal shell:
    ++ shell.stdenv.defaultNativeBuildInputs)
    ++ [shell.stdenv.cc.bintools];
    # We need to expose all the necessary env variables:
    env = [
      {
        name = "PKG_CONFIG_PATH";
        value = lib.makeSearchPath "lib/pkgconfig" shell.buildInputs;
      }
    ] ++ lib.mapAttrsToList lib.nameValuePair ({
      inherit (shell) NIX_GHC NIX_GHCPKG NIX_GHC_LIBDIR NIX_GHC_DOCDIR;
    # CABAL_CONFIG is only set if the shell was built with exactDeps=true
    } // lib.optionalAttrs (shell ? CABAL_CONFIG) {
      inherit (shell) CABAL_CONFIG;
    });
  };

  makeCompilerDeps = import ./make-compiler-deps.nix {
    inherit (pkgs.buildPackages.buildPackages) lib runCommand;
  };

  # Here we try to figure out which qemu to use based on the host platform.
  # This guess can be overridden by passing qemuSuffix
  qemuByHostPlatform = hostPlatform:
    # I'd prefer this was a dictionary lookup, with a fall through into abort,
    # that would make this more readable I guess.  I think there is some similar
    # mapping somewhere in haskell.nix
    if hostPlatform.isAarch32
    then "arm"
    else if hostPlatform.isAarch64
    then "aarch64"
    else if hostPlatform.isi686
    then "i386"
    else if hostPlatform.isx86_64
    then "x86_64"
    else abort "Don't know which QEMU to use for hostPlatform ${hostPlatform.config}. Please provide qemuSuffix";

  # How to run ldd when checking for static linking
  lddForTests = "${pkgs.pkgsBuildBuild.glibc.bin}/bin/ldd";

  # Key used by `uniqueWithName` and `checkUnique` to partition lists.
  # Derivations carry a name+version-encoded `.name`
  # (e.g. `ghc984-conduit-1.3.5.0`).  haskell.nix package values
  # don't -- they expose `.identifier.{name,version}` -- so we
  # synthesize a key with a space separator rather than the
  # derivation `"${name}-${version}"` shape, so a derivation key
  # can never collide with a package key derived from the same
  # words.  Items with neither share a bucket; correctness still
  # holds via the inner `lib.unique`, just at a slower path.
  #
  # When an `identifier.unit-id` is present, it is appended to the
  # key so two incarnations of `foo-1.2.3` with different inputs
  # land in different buckets.  Items without a unit-id keep
  # exactly the key they had before, so the lexicographic ordering
  # `uniqueWithName` produces via `builtins.attrValues
  # (groupBy ...)` is byte-stable.
  uniqueWithNameKey = x:
    if __typeOf x != "set" then "_notset"
    else let
      suffix = lib.optionalString
        (x ? identifier.unit-id && x.identifier.unit-id != null)
        " ${x.identifier.unit-id}";
    in
      if x ? name then x.name + suffix
      else if x ? identifier.name
        then "${x.identifier.name} ${x.identifier.version or ""}${suffix}"
      else "_noname";

  # Like `lib.unique`, but uses `uniqueWithNameKey` as a partition key so
  # `lib.unique` only has to scan within each bucket -- the common case
  # being one item per key, where this collapses to an O(n) walk.
  #
  # Items that share a key but differ structurally must both survive
  # -- this matches `lib.unique` semantics.  The bucket is an
  # optimization, not a truncation.
  uniqueWithName = list:
    lib.concatMap lib.unique
      (builtins.attrValues (builtins.groupBy uniqueWithNameKey list));

  # Check that items in `x` are "sufficiently" unique by `uniqueWithNameKey`.
  # Errors when two items share a key AND are structurally identical -- a
  # genuine redundant duplicate that `lib.unique` would collapse, and that
  # almost never reflects intent.
  # Warns (but passes) when items share a key but differ structurally --
  # typically a list-merge accident where an explicit override appended to
  # a default rather than replacing it (use `lib.mkForce`).  That case
  # used to pass silently; it stays allowed, but is flagged for visibility.
  checkUnique = msg: x:
    let
      grouped = builtins.groupBy uniqueWithNameKey x;
      # `lib.unique` would shrink the bucket -> structurally-identical dupes.
      structuralDupes = lib.filterAttrs
        (_: v: __length (lib.unique v) < __length v) grouped;
      # >1 entries that survive `lib.unique` -> distinct items sharing a key.
      nameOnlyDupes = lib.filterAttrs
        (_: v: __length v > 1 && __length (lib.unique v) == __length v) grouped;
    in
      if structuralDupes != {}
        then builtins.throw "Duplicate items found in ${msg} ${
          __toJSON (__attrNames structuralDupes)
        }"
      else if nameOnlyDupes != {}
        then builtins.trace
          "warning: items in ${msg} share a name but differ structurally (likely a list-merge that should use lib.mkForce): ${
            __toJSON (__attrNames nameOnlyDupes)
          }"
          x
      else x;

  types = import ./types.nix { inherit lib; };

  addPackageKeys = x: x // { package-keys = builtins.attrNames x.packages; };

  # A package's `.cabal` file as a repository's index has it, found by its
  # sha256 (the plan's `pkg-cabal-sha256`): a fixed-output derivation, so
  # its store path depends only on `name` and the hash -- a Hackage
  # revision fetched by URL (lib/load-cabal-plan.nix) with the same name is
  # the same path.  The index lists every revision of a package's `.cabal`
  # file, in order, under one name.  `indexes` are index tarballs
  # (`01-index.tar`, compressed or not) or directories holding a
  # `01-index.tar` (a repository as `cabal update` leaves it).
  cabalFileFromIndex = { name, pkg-name, pkg-version, sha256, indexes }:
    pkgs.buildPackages.runCommand name {
      outputHashMode = "flat";
      outputHashAlgo = "sha256";
      outputHash = sha256;
      inherit indexes;
      preferLocalBuild = true;
    } ''
      entry=${pkg-name}/${pkg-version}/${pkg-name}.cabal
      for index in $indexes; do
        if [ -d "$index" ]; then index=$index/01-index.tar; fi
        [ -f "$index" ] || continue
        n=1
        while tar -xOf "$index" --occurrence=$n "$entry" > candidate 2>/dev/null; do
          if [ "$(sha256sum < candidate | cut -d" " -f1)" = "${sha256}" ]; then
            mv candidate $out
            exit 0
          fi
          n=$((n + 1))
        done
      done
      echo "No $entry with sha256 ${sha256} in any of the project's repository indexes:" >&2
      for index in $indexes; do echo "  $index" >&2; done
      exit 1
    '';

  # `builtins.toFile` refuses text that references a derivation output
  # (e.g. `configureOptions = [ "--with-foo=${pkgs.foo}" ]` or a darwin
  # framework's `extra-lib-dirs:`).  Keep `toFile` for the usual
  # context-free text (no extra drv, unchanged hashes) and fall back to
  # `writeText` when the text carries derivation context.
  # A `package-description-override` is `.cabal` text or a `.cabal` file:
  # a path, a derivation (a Hackage revision lib/load-cabal-plan.nix
  # fetches), or a string naming a file in the store.
  isCabalFile = x: builtins.isPath x || lib.isDerivation x
    || (builtins.isString x && lib.hasPrefix "${builtins.storeDir}/" x);
  # The `.cabal` file for either.
  cabalFileOf = name: x: if isCabalFile x then x else textFile name x;

  textFile = name: text:
    if lib.any (c: c ? outputs || (c.allOutputs or false))
         (lib.attrValues (builtins.getContext text))
    then pkgs.writeText name text
    else builtins.toFile name text;
}

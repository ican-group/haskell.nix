# Build Cabal packages with AIHC (https://github.com/ai-haskell-compiler/aihc).
#
# AIHC is not a drop in replacement for GHC: it has its own dependency
# solver and its own store of installed libraries, and it never runs
# `Setup.hs` or cabal-install.  So none of the plan-nix / component builder
# machinery applies.  Instead a build is driven by the `aihc.lock` file of
# the package (made by `aihc build . --update`, much like a cabal freeze file):
#
# * The `sha256` and `cabal-sha256` keys of a Hackage entry give the fixed
#   hashes of its release archive and of its cabal file at the locked
#   revision, so every Hackage download is a fixed-output `fetchurl`.
# * The `depends` key of an entry gives the packages that it depends on.
#
# Evaluation therefore reads only the lock file (no IFD, no Hackage index),
# and `aihc` runs with `--locked --offline` in the sandbox.
#
# Each core or Hackage package of a lock gets its own derivation, whose output
# is that package's entry in the aihc store.  aihc-base and its dependencies
# share one derivation, because every build needs them.  A build makes a
# store of links to the entries of its dependencies and aihc builds only the
# new package, so changing the lock rebuilds only what changed.
#
# Adapted from scripts/nix/aihc-lock.nix of the aihc repository (public
# domain), which is how upstream builds aihc itself and happy.
{
  pkgs,
  # The aihc executable.  Its compiler identity is part of each store entry
  # name, so entries built by one aihc are not reused by another.
  aihc,
  # The C libraries that the packages link, as libffi or zlib.
  systemLibraries ? [],
  # The aihc options for each build, such as the optimization level.  At -O0
  # aihc runs no System FC pass; -O1 is what upstream uses for its own builds.
  buildFlags ? ["-O1"],
  # The aihc options for the local packages only, such as warning flags.  The
  # dependencies do not get them, so changing them does not rebuild those.
  localBuildFlags ? [],
  # More tools and environment for each build.
  extraInputs ? [],
  extraEnvironment ? "",
  # The Haskell build tools that aihc runs on `.y`, `.x` and `.hsc` sources.
  # aihc looks up `happy` and `alex` on the PATH and `hsc2hs` through
  # AIHC_HSC2HS (without it, it would try to download a prebuilt hsc2hs).
  # null leaves the tool out.  The nixpkgs builds are used because they are
  # in cache.nixos.org and their closures do not contain a GHC.
  happy ? pkgs.buildPackages.haskellPackages.happy,
  alex ? pkgs.buildPackages.haskellPackages.alex,
  hsc2hs ? pkgs.buildPackages.haskellPackages.hsc2hs,
  # How to plan the lock again, for the errors about a lock that lacks
  # something.
  lockUpdateHint ? "plan the lock again with `aihc plan . --update`",
}: let
  aihcPlatforms = import ./aihc-platforms.nix { inherit lib; };
  inherit (pkgs) lib;

  # aihc (and so `aihc`, given by the caller) runs on the build platform and
  # generates native code for the host platform.  haskell.nix does not set
  # up a cross toolchain (linker, C library) for that yet.
  platform =
    if pkgs.stdenv.hostPlatform != pkgs.stdenv.buildPlatform
      then throw "aihc: cross compilation is not supported yet (the build platform is ${pkgs.stdenv.buildPlatform.config}, the host ${pkgs.stdenv.hostPlatform.config})"
      else aihcPlatforms.forPlatform pkgs.stdenv.hostPlatform;

  release = entry: "${entry.name}-${entry.version}";
  hackageUrl = entry: "https://hackage.haskell.org/package/${release entry}";

  # The unpacked release archive, laid out as the aihc download cache keeps
  # it.  The `.complete` marker holds the digest of the archive.
  hackageSource = entry:
    pkgs.runCommand "aihc-hackage-${release entry}" {
      src = pkgs.fetchurl {
        url = "${hackageUrl entry}/${release entry}.tar.gz";
        sha256 = entry.sha256 or (throw "aihc: ${release entry} has no sha256 key in the lock; ${lockUpdateHint}");
      };
    } ''
      mkdir -p "$out"
      tar -xzf "$src" -C "$out" --strip-components=1
      printf '%s' ${entry.sha256} > "$out/.complete"
    '';

  # The cabal file at the locked revision.
  hackageCabalFile = entry:
    pkgs.fetchurl {
      name = "${release entry}-r${toString entry.revision}.cabal";
      url = "${hackageUrl entry}/revision/${toString entry.revision}.cabal";
      sha256 = entry.cabal-sha256 or (throw "aihc: ${release entry} has no cabal-sha256 key in the lock; ${lockUpdateHint}");
    };

  # Shell commands that put the Hackage entries into the aihc cache at
  # "$XDG_CACHE_HOME/aihc".  A locked plan reads only these files.  aihc
  # writes generated files into the source of each package, so each source is
  # a writable copy.
  cacheCommands = entries: let
    hackage = builtins.filter (entry: entry.source == "hackage") entries;
  in ''
    mkdir -p "$XDG_CACHE_HOME/aihc/hackage" "$XDG_CACHE_HOME/aihc/hackage-query/cabal"
    ${lib.concatMapStrings (entry: ''
        cp -R --no-preserve=mode ${hackageSource entry} "$XDG_CACHE_HOME/aihc/hackage/${release entry}"
        ln -s ${hackageCabalFile entry} "$XDG_CACHE_HOME/aihc/hackage-query/cabal/${release entry}-r${toString entry.revision}.cabal"
      '')
      hackage}
  '';

  # A lock value in TOML.  A list is valid TOML in its JSON form.
  renderValue = value:
    if builtins.isAttrs value
    then "{${lib.concatStringsSep ", " (lib.mapAttrsToList (key: item: "${builtins.toJSON key} = ${renderValue item}") value)}}"
    else builtins.toJSON value;

  renderLock = lock: entries: ''
    format = ${toString lock.format}
    compiler = ${builtins.toJSON lock.compiler}
    [platforms]
    ${platform.lockPlatform} = [
    ${lib.concatMapStrings (entry: "  ${renderValue entry},\n") entries}]
  '';

  # `cas` in an aihc store is not a store entry: it is the build cache that
  # each aihc process writes to.  It is neither linked into a store nor kept
  # in an output.

  # Shell commands that add links to the entries of each store to the store
  # at "$TMPDIR/store".
  linkCommands = stores: ''
    mkdir -p "$TMPDIR/store"
    for store in ${lib.concatStringsSep " " stores}; do
      for directory in "$store"/*; do
        [ "$(basename "$directory")" = cas ] && continue
        mkdir -p "$TMPDIR/store/$(basename "$directory")"
        for entry in "$directory"/*; do
          ln -s "$entry" "$TMPDIR/store/$(basename "$directory")/$(basename "$entry")"
        done
      done
    done
  '';

  # Shell commands that move the entries this build made (the directories
  # that are not links to dependency entries) from "$TMPDIR/store" to $out.
  collectCommands = name: ''
    cd "$TMPDIR/store"
    for directory in *; do
      [ "$directory" = cas ] && continue
      for entry in "$directory"/*; do
        if [ ! -L "$entry" ] && [ -d "$entry" ]; then
          mkdir -p "$out/$directory"
          mv "$entry" "$out/$directory/"
        fi
      done
    done
    if [ ! -d "$out" ]; then
      echo "aihc: the build of ${name} made no store entry" >&2
      exit 1
    fi
  '';

  # A derivation that runs a script with aihc and the tools its builds need.
  runAihc = name: script:
    pkgs.runCommandCC name {
      # aihc compiles C with clang and archives with the LLVM tools.
      nativeBuildInputs =
        [
          aihc
          pkgs.buildPackages.coreutils
          pkgs.buildPackages.llvmPackages.bintools
          pkgs.buildPackages.llvmPackages.clang
        ]
        ++ lib.optional (happy != null) happy
        ++ lib.optional (alex != null) alex
        ++ extraInputs;
      buildInputs = systemLibraries;
      passthru = { inherit aihc platform; };
    } (''
      export LANG=C.UTF-8
      export LC_ALL=C.UTF-8
      export HOME="$TMPDIR"
      export XDG_CACHE_HOME="$TMPDIR/cache"
      # Plain progress lines, not a live display.
      export TERM=dumb
      # Use the core libraries embedded in the aihc executable.
      unset AIHC_CORE_LIBS_ROOT
      export CPATH="${lib.makeSearchPathOutput "dev" "include" systemLibraries}''${CPATH:+:$CPATH}"
      export LIBRARY_PATH="${lib.makeLibraryPath systemLibraries}''${LIBRARY_PATH:+:$LIBRARY_PATH}"
    ''
    + lib.optionalString (hsc2hs != null) ''
      export AIHC_HSC2HS=${hsc2hs}/bin/hsc2hs
    ''
    + extraEnvironment
    + script);

  # Build the packages of the entries into a store that has the entries of
  # the given stores.  The output has only the new entries.
  #
  # A main module with no imports requests the packages; each entry is a goal
  # (`--package`), so the plan agrees with the lock.  The entries and stores
  # are sorted, so two locks with the same packages give one derivation.
  buildEntries = name: lock: unsortedEntries: unsortedStores: let
    entries = lib.sort (a: b: a.name < b.name) unsortedEntries;
    stores = lib.sort (a: b: a < b) (map toString unsortedStores);
  in
    runAihc name (''
      ${cacheCommands entries}
      ${linkCommands stores}
      mkdir "$TMPDIR/main"
      cd "$TMPDIR/main"
      touch Main.hs
      cp ${pkgs.writeText "${name}.lock" (renderLock lock entries)} aihc.lock
      aihc build Main.hs --only-dependencies --locked --offline \
        --target ${platform.target} --store "$TMPDIR/store" --build-root "$TMPDIR/build" \
        ${lib.escapeShellArgs (buildFlags ++ lib.concatMap (entry: ["--package" entry.name]) entries)}
    '' + collectCommands name);

  # The packages of one lock.
  #
  # `packages` has one store derivation for each core and Hackage entry and
  # `store` has the entries of all of them (as links).  Local entries are not
  # in the result; `buildPackage` builds those.
  forLock = lockFile: let
    lock = builtins.fromTOML (builtins.readFile lockFile);
    entries = lock.platforms.${platform.lockPlatform}
      or (throw "aihc: ${toString lockFile} has no plan for ${platform.lockPlatform} (aihc target ${platform.target}); ${lockUpdateHint}");
    byName = builtins.listToAttrs (map (entry: {
        inherit (entry) name;
        value = entry;
      })
      entries);
    built = builtins.filter (entry: entry.source != "local") entries;

    # A core or Hackage entry is built in a derivation of its own, from the
    # lock alone, so it cannot depend on a local package (whose source is in
    # the project).  Say so, rather than fail on a missing attribute.
    dependsOf = entry:
      let depends = entry.depends or (throw "aihc: ${entry.name} has no depends key in the lock; ${lockUpdateHint}");
          locals = builtins.filter (dependency: (byName.${dependency}.source or "") == "local") depends;
      in if entry.source != "local" && locals != []
        then throw "aihc: ${release entry} (${entry.source}) depends on the local package(s) ${lib.concatStringsSep ", " locals} in ${toString lockFile}; haskell.nix builds each core and Hackage package of a lock without the local sources, so it cannot build this plan"
        else depends;
    # The transitive dependencies of each entry.  The attribute set is lazy,
    # so each closure is computed once.
    closures = builtins.mapAttrs (_: entry: lib.unique (lib.concatMap (dependency: [dependency] ++ closures.${dependency}) (dependsOf entry))) byName;

    # A main module always needs aihc-base, so aihc-base and its dependencies
    # are in each build.  One derivation builds them.
    baseNames = ["aihc-base"] ++ closures.aihc-base;
    baseEntries = builtins.filter (entry: builtins.elem entry.name baseNames) built;
    base = buildEntries "aihc-base-libraries" lock baseEntries [];

    package = entry: let
      dependencies = builtins.filter (dependency: !(builtins.elem dependency baseNames)) closures.${entry.name};
    in
      buildEntries "aihc-${release entry}" lock
        (baseEntries ++ map (dependency: byName.${dependency}) dependencies ++ [entry])
        ([base] ++ map (dependency: packages.${dependency}) dependencies);

    packages = builtins.listToAttrs (map (entry: {
        inherit (entry) name;
        value =
          if builtins.elem entry.name baseNames
          then base
          else package entry;
      })
      built);
  in {
    inherit packages lock entries;
    store = pkgs.runCommand "aihc-store" {} ''
      ${linkCommands (lib.unique (builtins.attrValues packages))}
      mv "$TMPDIR/store" "$out"
    '';
    # One derivation that builds every core and Hackage package of the lock.
    # One aihc process builds them in parallel, so this is faster than
    # `packages` from cold, but any change to the lock rebuilds all of them.
    dependencies = buildEntries "aihc-lock-dependencies" lock built [];
    cache = cacheCommands entries;
  };

  # Run aihc on the local packages of a lock, with the core and Hackage
  # packages from `forLock`, so a change to the local sources builds only
  # the local packages.  `src` has the package (or the project with its
  # packages); `script` runs in a writable copy of it, with `lockFile` as its
  # aihc.lock (aihc reads the lock of the project root, so a `lockFile` that
  # is not "''${src}/aihc.lock" must be put there), the store at
  # "$TMPDIR/store" and these aihc options in "''${aihcFlags[@]}".
  buildLocal = {
    name,
    src,
    lockFile ? "${src}/aihc.lock",
    script,
    # Build all the core and Hackage packages in one derivation (the
    # `dependencies` of `forLock`) instead of one derivation each.
    oneDependencyBuild ? false,
    passthru ? {},
  }: let
    locked = forLock lockFile;
    storeCommands =
      if oneDependencyBuild
      then linkCommands [locked.dependencies]
      else "cp -R --no-preserve=mode ${locked.store} \"$TMPDIR/store\"";
    # The text of the lock, not its path: `lockFile` may be in the eval
    # system's copy of the source (`evalSrc`), which the build should not need.
    lockCopy = pkgs.writeText "aihc.lock" (builtins.readFile lockFile);
  in
    (runAihc name ''
      ${locked.cache}
      # The entries of the dependencies are links.  The build writes the
      # entries of the local packages beside them.
      ${storeCommands}
      cp -R --no-preserve=mode ${src} "$TMPDIR/source"
      cd "$TMPDIR/source"
      cp ${lockCopy} aihc.lock
      aihcFlags=(--locked --offline --target ${platform.target} --store "$TMPDIR/store" --build-root "$TMPDIR/build" ${lib.escapeShellArgs (buildFlags ++ localBuildFlags)})
      ${script}
    '').overrideAttrs (old: {
      passthru = old.passthru // { inherit (locked) packages store dependencies; } // passthru;
    });

  # Build the executables of a local package with the plan of its lock.
  # aihc runs with `input` as its input: a package directory, a main module
  # or a project target.  The executables end up in "$out/bin".
  buildPackage = {
    name,
    src,
    lockFile ? "${src}/aihc.lock",
    input ? ".",
    # The executables to build.  An empty list builds each executable.
    executables ? [],
    oneDependencyBuild ? false,
    passthru ? {},
  }: buildLocal {
    inherit name src lockFile oneDependencyBuild passthru;
    script = ''
      aihc build ${lib.escapeShellArg input} "''${aihcFlags[@]}" --output "$out/bin" \
        ${lib.escapeShellArgs (lib.concatMap (executable: ["--executable" executable]) executables)}
    '';
  };

  # Build one test suite of a local package and copy it to "$out/bin".
  # `aihc test` always runs the test suites it builds, so the test runs as
  # part of this build too.
  buildTest = {
    name,
    src,
    lockFile ? "${src}/aihc.lock",
    package,
    input ? ".",
    testSuite,
    passthru ? {},
  }: buildLocal {
    inherit name src lockFile passthru;
    script = ''
      aihc test ${lib.escapeShellArg input} "''${aihcFlags[@]}" --test-suite ${lib.escapeShellArg testSuite}
      # aihc puts the executable under the build root; where depends on the
      # aihc version, so look for it.
      exe=$(find "$TMPDIR/build" -type f -name ${lib.escapeShellArg testSuite} -perm -u+x | head -n 1)
      if [ -z "$exe" ]; then
        echo "aihc: no executable of the test suite ${testSuite} of ${package} under the build root" >&2
        find "$TMPDIR/build" -maxdepth 3 >&2
        exit 1
      fi
      mkdir -p "$out/bin"
      cp "$exe" "$out/bin/"
    '';
  };

  # Install the library of a local package and keep its entry, laid out as
  # an aihc store: `<target directory>/<package>-<version>`.  aihc installs a
  # local package under the build root, not the store, and without the hash
  # suffix that the entries of the store have (the glob takes either).  The
  # entry is only of use to aihc.
  buildLibrary = {
    name,
    src,
    lockFile ? "${src}/aihc.lock",
    input ? ".",
    package,
    version,
    passthru ? {},
  }: buildLocal {
    inherit name src lockFile passthru;
    script = ''
      aihc install ${lib.escapeShellArg input} "''${aihcFlags[@]}"
      for entry in "$TMPDIR"/build/*/${package}-${version}*; do
        if [ -d "$entry" ]; then
          mkdir -p "$out/$(basename "$(dirname "$entry")")"
          cp -R "$entry" "$out/$(basename "$(dirname "$entry")")/"
        fi
      done
      if [ ! -d "$out" ]; then
        echo "aihc: the build of ${name} made no entry for ${package}-${version}" >&2
        exit 1
      fi
    '';
  };

  # The core libraries (aihc-rts, aihc-prim, aihc-base and friends) installed
  # for the native target, with no lock: a core-only plan needs no Hackage.
  coreLibs = runAihc "aihc-core-libs" (''
    mkdir -p "$TMPDIR/store" "$TMPDIR/main"
    cd "$TMPDIR/main"
    touch Main.hs
    aihc build Main.hs --only-dependencies --offline \
      --target ${platform.target} --store "$TMPDIR/store" --build-root "$TMPDIR/build" \
      ${lib.escapeShellArgs buildFlags}
  '' + collectCommands "aihc-core-libs");
in {
  inherit platform runAihc forLock buildLocal buildPackage buildTest buildLibrary coreLibs linkCommands cacheCommands;
}

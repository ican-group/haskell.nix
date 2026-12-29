This file contains a summary of changes to Haskell.nix and `nix-tools`
that will impact users.

## December 28, 2026

  * Committed plans: a project's `plans` option names a directory of
    `plan.json` files (written by `project.plans.update`, one per
    compiler, builder and platform) that are used instead of solving the
    plan, with no import from derivation for it.  See the `plans` option.
    A stale plan fails evaluation; `plansStale = "solve"` warns and solves
    instead.  `plans` can also be given to `tool'`/`tools'` and shell
    `tools`.  With a committed plan, `project.plan-nix` is that plan (no
    solve), so `haskell-nix.roots` links it.  A committed plan is the
    planner's `plan.json` with a small `haskell-nix` header (fingerprint,
    index-state, platforms): no generated Nix and no `.cabal` text.
  * haskell.nix reads only `plan.json`, for solved plans too, using the
    package information the new nix-tools writes into it (see the
    December 25 nix-tools entry).  A revised Hackage `.cabal` file is now
    fetched when the component is built (by the plan's
    `pkg-cabal-sha256`) rather than passed as text, and packages without
    a revision use the `.cabal` file in their tarball: with the new
    nix-tools every Hackage component is rebuilt once.
    `package-description-override` also takes a file.  Plans from an
    older nix-tools (and `materialized` plans) are read as before, and so
    are those of the projects that build compilers (hadrian, the
    stable-haskell stages and their tools, libffi-wasm) and of
    v2-cabal-install and iserv-proxy (`legacyPlanReader`), which keeps
    their derivations unchanged.
  * haskell.nix ships plans (`plans/`) for the hackage tools and packages
    its CI uses (cabal-install, hoogle, haskell-language-server, hello
    and others, through `tool'`/`hackage-package`) and for
    hackage-overlay-repo-tool (not yet for hadrian).  A shipped plan is under a directory named by its planning
    inputs' hash, so it is only used for exactly those inputs; anything
    else is solved as before, and a stale shipped plan warns and solves.
    Shipped plans are solved at the index-state recorded in them, so a
    tool at version "latest" stays at the version that was latest when
    the plans were written, until they are regenerated with
    `nix run .#update-internal-plans` (on x86_64-linux; darwin plans are
    solved there too, though evaluating them builds a few small darwin
    derivations, so it needs an aarch64-darwin builder).  Give an explicit `index-state` (or `plans`) to
    choose otherwise.  When no shipped plan applies, derivations are
    unchanged.
  * A committed plan's fingerprint identifies the compiler by its version
    and its boot packages (the source's hash, or a stable-haskell
    compiler's boot unit ids) and the planner by its nix-tools release, so
    repinning either makes plans stale (regenerate the shipped plans after
    a repin).  `inputMap` values are fingerprinted by their content (rev,
    narHash, fixed-output hash, or store path), not by a masked path.  A
    plan whose index-state is newer than haskell.nix's latest is stale
    rather than an "Unknown index-state" error.
  * A committed plan's fingerprint also records the versions of the
    pkg-config modules it uses (Cabal hashes them into the unit ids, and
    they come from nixpkgs), so a nixpkgs with others makes it stale.
    A shipped plan that uses pkg-config modules is in a `pkgconfig-<hash>`
    subdirectory of its key, and plans are shipped for both nixpkgs pins.
  * hpack: whether a local package's `.cabal` file is generated, and which
    file the fingerprint hashes, is decided from the source as the source
    filter leaves it, as plan-nix sees it (a gitignored, generated `.cabal`
    file beside `package.yaml` is ignored with `cleanGit`).  With the
    project's own `hpack`, the builders get the generated `.cabal` file as
    text, so editing another file of the project no longer rebuilds the
    package.
  * A revised `.cabal` file from a repository other than Hackage
    (head.hackage, a hackage-repo-tool repository, ...) is taken from that
    repository's index, by its hash, rather than fetched from a revision
    URL such repositories may not serve.
  * A committed plan's Hackage index-state is given to `make-install-plan`
    (`HASKELL_NIX_HACKAGE_INDEX_STATE`) rather than written into the
    project text, so a project's `index-state:` for another repository
    only (head.hackage, say) no longer drops it.
  * A committed plan records which local packages' `.cabal` files hpack
    generates (`hpack-generated` in its `haskell-nix` header), and the
    plan check of a source that must be built to be read
    (`fetchFromGitHub`, a derivation) takes it unfiltered: a project with
    such a source and a committed plan evaluates without import from
    derivation (its project text must then be given as `cabalProject`,
    and `projectFileName` to `project'`, which otherwise read the source).
  * `update-internal-plans` keeps the plans of the platforms it did not
    collect (a run with fewer `SYSTEMS`), and keeps the old plans when
    `nix-eval-jobs` fails.

## December 27, 2026

  * Projects for an Android host get `constraints: network <4.0.0.0 ||
    >4.0.1.0`: those network releases fail to build there
    (`Variable not in scope: size_sa_family_t`).  The solver picks an
    earlier network, or a later release that has the fix.

## December 25, 2026

  * nix-tools and nix-tools-sh `make-install-plan` write more into
    `plan.json`, so that haskell.nix can read everything it needs from it
    (see the committed plans work): for each unit its `build-type`,
    `cabal-version`, `license`, pkg-config names and Hackage revision
    (`pkg-cabal-revision`); per component its `extra-libraries`,
    `frameworks` and `pkgconfig-depends`; and for local and
    `source-repository-package` packages their source fields, package
    files and every component's `build-depends`.  A unit's
    `configure-args` now hold only what the project's configuration
    chose (`--enable-X`/`--disable-X`, `--ghc-option=` and other
    `--PROG-option=`, `--configure-option=`, `--extra-...-dirs=`, ...):
    `--dependency=`, `--flags=`, `--cid=`, `--package-db=`, `--with-PROG=`
    and the install directories follow from the plan and are left out
    (nothing in haskell.nix reads them), which halves a `plan.json`.
    `make-install-plan` also takes a Hackage index-state from
    `HASKELL_NIX_HACKAGE_INDEX_STATE`, which applies when the project
    leaves Hackage at `HEAD` and keeps the project's index-states for its
    other repositories.  haskell.nix uses the pinned nix-tools releases,
    so nothing changes until they are released and repinned.

## December 19, 2026

  * The nixpkgs pins `nixpkgs-unstable` and `nixpkgs-2605` are updated to
    2026-12-17.  Everything is rebuilt.
  * haskell.nix copies sources with `rsync --no-perms`.  rsync 3.5.1 and
    later (3.5.2 is in the new nixpkgs) also set the mode of symlinks, and
    on a Linux kernel older than 6.6 that fails for symlinks in /nix/store,
    so plans of sources with symlinks (hadrian's, for one) failed to build.
  * v1 builder: the tools GHC and the v2 slices are built with (hadrian,
    alex, happy, hscolour and the v2 builder's cabal-install) now get the
    unit ids of #2731 too, and the internal `uniqueUnitIds` option is gone.
  * The `generated` output of the hadrian GHCs now has ghc-boot's
    `GHC/Version.hs` (a `.hss` typo left it out).
  * GHC 9.14 (hadrian builds and ghc914-sh) on aarch64-darwin:
    `ld -dead_strip` can now remove unused code compiled with the native
    code generator, as GHC sets subsections via symbols there and starts a
    linker atom at each function's info table.  Based on
    simplex-chat/haskell.nix#13, for #2735.
  * Android (`*-android-prebuilt`): nixpkgs now uses NDK 30, whose headers
    reject a compiler target without an API level.  The NDK clang wrapper
    now passes `-target aarch64-linux-android<sdk>` (the API level is
    `androidSdkVersion`), and defines `__ANDROID_API__` the same way clang
    does for that target, so the two definitions don't clash.
    Older NDKs (before 24, whose clang defines it differently) are left
    as they were.  At API 29 and above that target would make clang use
    native ELF TLS, which GHC's RTS linker can't load for Template
    Haskell, so the wrapper passes `-femulated-tls` to keep emulated TLS
    as before.
  * Android with GHC 9.12 (armv7a, which uses the LLVM backend): NDK 30's
    clang is version 21, above the newest LLVM GHC 9.12's configure
    accepts, so GHC fell back to a bare `clang` for assembling LLVM
    output and picked up a host clang.  GHC 9.12 now accepts LLVM up to
    21 on Android, as 9.10 already did for its own limit.
  * v2 builder, ghcjs: build-machine executables (two-stage build tools)
    now get a RUNPATH for the shared C libraries they link.  With
    nixpkgs' zlib 1.4 the zlib `.pc` file links `libz.so`, not `libz.a`,
    and those executables could not find it when run.
  * GHC 9.14.2 (hadrian builds) can now be booted from GHC 9.14, such as
    nixpkgs' new `ghc9142`: hadrian builds template-haskell-lift, text
    and parsec in stage 0 only when the boot compiler is older than 9.14
    (GHC #28273).
  * The ghc wrappers of both builders (and of shells) now run ghc with
    `+RTS -A64m -RTS` when it compiles in parallel (`-j`, `-jN` with
    N > 1, or `-jsem`, including inside cabal's `@` response files).  A
    larger allocation area means far fewer stop-the-world minor GCs
    across the N capabilities: a JuicyPixels library build took 25% less
    time on x86_64-linux.  It costs 64 MB of resident memory per
    capability.  An explicit `+RTS -A… -RTS` still wins, and unit ids are
    unchanged.

## December 18, 2026

  * Evaluation no longer builds the `spdx-json` derivation when nixpkgs
    ships an SPDX license list version that has no copy in `materialized/`.
    The license list is then read straight from nixpkgs'
    `spdx-license-list-data` output, which can be substituted from
    cache.nixos.org, so evaluating with `--max-jobs 0` works on a cold
    store.  A copy of SPDX 3.28.0 (nixpkgs 26.05 and unstable) is added
    too, so those need no import from derivation for it.  No derivation
    changes.  See #2734.
  * Cross compilers: `haskell-nix.roots` now also links the plans of the
    iserv-proxy projects' build-platform twins (`buildProject`).  The
    profiled iserv-proxy-interpreter's twin has a plan of its own (its
    `profiling: True` cabal.project with the build platform's compiler),
    and evaluating a cross project (one with Template Haskell at least)
    needs it, but it was in no Hydra job.
    Evaluating with `--max-jobs 0` failed on a cold store when the binary
    cache did not have it.  Only `roots` changes, no project derivation
    does.  See #2734.

## December 17, 2026

  * v1 builder: the unit id of a library now depends on its source,
    patches, GHC options and configure flags, as it does with
    cabal-install and the v2 builder, not only on its version, flags and
    dependencies.  Two different builds of a package used to get the same
    id and shared library name, and HLS could fail with `undefined symbol`
    when a project built one of HLS's own dependencies with other GHC
    options (#2731).  All libraries built with the v1 builder are rebuilt.
    If you set `--ipid` in `configureFlags` to work around this, you can
    remove it.
  * v2 builder: dynamically linked executables and shared libraries keep
    the rpath to every dependency they load.  Executables used to lose
    the rpath to the slices of their non-boot dependencies, and a library
    whose dependencies' shared libraries shared a directory kept only one
    of them (on macOS, a ghc914-sh executable linked with `-dynamic`
    could not find `libHSrts-fs`).  All v2 slices and the ghc914-sh
    compilers are rebuilt.

## December 16, 2026

  * v1 builder, musl: `LD_LIBRARY_PATH` (the musl libstdc++, for Template
    Haskell code that uses C++) is now set for ghc and haddock only, not
    for the whole build.  Build tools that are glibc C++ programs, such
    as `protoc`, crashed when they loaded the musl libstdc++.  Test runs
    (`haskellLib.check`) still have it.  All musl components built with
    the v1 builder will rebuild.

    Musl shells that use the v1 ghc wrapper (v1 `shellFor`, `env`, and
    `ghcWithPackages` and `ghcWithHoogle` with either builder) now set it
    for ghc and haddock too.  Template Haskell code that uses C++ works in
    them now, but glibc C++ programs that ghc itself runs (`protoc` from a
    `-pgmF` preprocessor for instance) will crash.  Running those directly
    in the shell still works.

## December 15, 2026

  * GHC 9.14 cross compilers (every target, was armv7a Android only) and
    `ghc914-sh`: when the external interpreter dies during a Template
    Haskell splice, the build now fails at once with the real error
    instead of hanging at the next splice (GHC #28243).

## December 14, 2026

These four changes make evaluating a project much cheaper without
changing what it builds.  For cardano-node's hydra jobs, for example,
evaluation allocates 13.4 GB instead of 23.6 GB and needs 3.1 GB of
memory instead of 10.7 GB.  The derivations should be the same as
before, so updating a project to them should not rebuild anything (other
entries may).

A project needs no changes unless it reads the module system's
`options` for packages (see the third and fourth items).  Some modules
make packages slow to evaluate again (see the fourth item): a
per-package rule written that way loses most of the saving.  To check
an update, compare the drvPaths of the project's jobs before and after
it.  If they differ, also evaluate with `rawPlanPackages = false`; if that
gives the old drvPaths, please report it with the module that makes the
difference.

  * `shellFor` no longer evaluates the project again for each call.  It
    was `(appendModule { shell = args; }).shell`; now it merges `args`
    into the project's `shell` option.  The shells are the same as
    before, including the cross shells of `crossPlatforms` (which get the
    arguments too) and the project's overlays (`extend`,
    `appendOverlays`), which are applied to `shell` as before.  A project
    that makes several shells with `shellFor` no longer pays for a
    package set for each.

  * Shells with `withHoogle` and no `tools.hoogle` now share one hoogle
    per compiler (`haskell-nix.shellHoogle` and `shellHoogle'`).  Before,
    each shell evaluated hoogle's project of its own.

  * The options of `modules/component-options.nix` and
    `modules/package-options.nix` (`ghcOptions`, `doHaddock`,
    `configureFlags` and the rest of those that a package or component
    inherits from the level above) are now declared only for the package
    set, not again for every package and component.  Setting them on a
    package or component, and reading them from `config`, works as
    before.  Misspelt options give the same errors as before.  Evaluating
    a package set takes about a third less time and memory.

    `options.packages.<name>.<option>` and
    `options.packages.<name>.components.<...>.<option>` no longer exist
    for these options.  Code that reads their `definitions`, `isDefined`
    or `highestPrio` there needs to look at the values instead.
    Declaring one of these options again for a package (in a per-package
    rule, for example) used to be an error ("already declared").  It is
    now allowed, but it makes a separate option that does not inherit the
    value of the level above.

  * The packages of a cabal project (`cabalProject`, `cabalProject'`,
    and flakes and `hix` made from them) are now made straight from its
    plan.  The definitions the project has for `packages.<name>` (by
    package name or by unit id) are merged into them option by option.
    Stack projects are evaluated as before.

    The package configs are the same as before.  Function modules
    (`packages.foo = { config, ... }: { ... }`) are called with the
    package's config, as the module system would call them, and `mkIf`,
    `mkMerge` and priorities work as before.  A package is still
    evaluated as a submodule (as slowly as before) when one of its
    modules needs the module system:
      - a module that declares options, or sets `_module`,
        `freeformType` or `disabledModules`;
      - a function module that asks for `options` (or `extendModules`,
        `moduleType`, `_prefix` or `_class`);
      - a function module for a component
        (`packages.foo.components.library = { config, ... }: ...`);
      - a definition of `allComponent` or `_module`;
      - a definition of an option that does not exist, so that the
        error is the module system's.

    Per-package rules still work, and they are subject to the same
    conditions.  These are modules that declare
    `options.packages = lib.genAttrs config.package-keys (_:
    lib.mkOption { type = lib.types.submodule rule; })`, as cardano-node
    does to add `-Werror` to its local packages.  A rule is called for
    every package, so if it needs the module system (for example if
    `rule` declares options, or asks for `options`), every package is a
    submodule again and most of this change's saving is lost.
    Something like `{ config, lib, ... }: lib.mkIf config.package.isLocal
    { ... }` keeps it.

    `options.packages.<key>` no longer has sub-options.  The
    `install-plan` modules define `plan-planned` and
    `plan-configure-args` rather than `packages`.  Setting
    `rawPlanPackages = false` in a project module evaluates every package
    as a submodule, as before this change; use it to rule this change
    out when debugging.

## December 12, 2026

  * GHC 9.8 to 9.14 and `ghc914-sh`, every platform: libraries are passed
    to the linker in a deterministic order, so linked outputs are
    reproducible across machines (GHC #26838, backported).  This was
    already done for Android with 9.14.
  * `ghc914-sh`: the runtime linker handles x86_64 Darwin thread-local
    variables (TLV relocations) in loaded objects.

## December 11, 2026

  * aarch64-darwin with GHC 9.10 and later: the rts is built without the
    large address space again, as it was up to 9.8 and is for `ghc914-sh`
    (`disableLargeAddressSpace` defaults to true there, for iOS apps).
    Since 9.10 the setting had not reached the rts, so programs reserved
    1 TiB of address space at start-up.  To keep the large address space,
    use the compiler's `.override { disableLargeAddressSpace = false; }`.

  * Android targets are reported to Cabal as Android again with GHC 9.10
    and later (hadrian and `ghc914-sh`), as they were up to 9.8:
    `os(android)` and, on armv7a, `arch(arm)` are now true and `os(linux)`
    is false.  The compilers had been reporting `armv7-unknown-linux` /
    `aarch64-unknown-linux`.  An Android project whose dependencies
    have been taking their `os(linux)` branches will now take their
    Android ones, which may change what they build.
  * armv7a-android with GHC 9.12.3 and later: module initializers run
    again.  Foreign exports are registered and cost-centre, IPE and HPC
    data are set up.
  * armv7a-android with GHC 9.14: bytestring's UTF-8 validation no longer
    crashes (SIGBUS) on unaligned input.
  * Android with GHC 9.10 and later: `disableLargeAddressSpace` (and so
    `.smallAddressSpace`) takes effect again on 64-bit targets.
  * Android with GHC 9.14: libraries are passed to the linker in a
    deterministic order, so builds are reproducible across machines.

## December 10, 2026

  * Ready-made CI shells ("devx"): a GHC (its `.small` variant), cabal,
    the common C libraries and optionally HLS and hlint, the IOG
    libraries, or a static (musl) or JavaScript toolchain.  Hydra builds
    them and they are published to `ghcr.io/ican-group/devx` for each
    master commit; the `ican-group/haskell.nix/.github/actions/devx`
    action installs one in a GitHub Actions job (`shell: devx {0}`).
    They are also flake outputs
    (`nix develop .#devx.x86_64-linux.shells.ghc912-iog`).  See
    [devx shells](https://ican-group.github.io/haskell.nix/reference/devx.html).
  * devx shells for aarch64-linux (GitHub's `ubuntu-24.04-arm` runners):
    native `ghc914` and `ghc914-sh` shells for now.  Hydra builds them
    (`hydraJobs.aarch64-linux.devx`) although CI does not otherwise cover
    aarch64-linux.
  * The flake's `devShells` are now those of the compilers CI tests
    (`ghc967`, `ghc984`, `ghc9103`, `ghc9124`, `ghc9142`, `ghc9142llvm`,
    `ghc914-sh`), all with the default compiler's cabal-install.  Every
    `nix develop` of the flake used to fail evaluating the shells of
    older GHCs.

## December 7, 2026

  * Hadrian-built GHCs (9.4 and later) now put their profiling libraries
    in a separate `prof` output, and their `out` output no longer refers
    to `prof` or `doc`.  `haskell-nix.compiler.<ghc>` is still the whole
    GHC: a small derivation that merges `out` and `prof` with symlinks
    (docs in `doc`), with the same closure as before.  `.small` is now
    that build's `out` (1.2 GiB instead of 3.2 GiB for ghc9142 on
    x86_64-linux), so it no longer needs a second GHC build, and it keeps
    the profiled RTS ways in its `settings` (`-prof` fails for want of
    the libraries).  The JavaScript and WebAssembly GHCs, which have no
    profiling libraries, are not split.  `splitOutputs = false` restores
    the old single build.  Every hadrian GHC is rebuilt once.

## December 6, 2026

  * The GHCs haskell.nix builds itself (all but `ghc914-sh`) have a
    `.small` variant (`haskell-nix.compiler.ghc9142.small`): the same
    compiler built without profiling libraries or Haddock documentation,
    for dev shells, container images and CI caches.  It is a separate GHC
    build.  Use it as a toolchain rather than as a project's
    `compiler-nix-name`: it lists no profiled RTS ways, which
    haskell.nix's eval-time stand-in for GHC assumes.  The GHC derivation
    also takes `enableHaddockDocs ? true`, and `enableLibraryProfiling =
    false` now takes effect for hadrian builds (GHC 9.4 and later),
    which used to ignore it.  Existing compilers are unchanged.

## December 2, 2026

  * Added GHC 9.14.2 (`ghc9142`).  `ghc914` (and `ghc914llvm`) now
    mean 9.14.2, and `ghc9141` now warns that 9.14.2 is the latest 9.14
    release.

## December 1, 2026

  * A component's haddock derivation now uses only the `doc` output of
    its dependencies' haddock derivations.  It used to read their docs
    package DBs from their `configFiles` output too, which a
    `shellFor { withHoogle = true; }` does not keep alive: once the
    garbage collector had removed those, any change below a package
    rebuilt the haddock derivation of every package in the closure, docs
    included (Nix warned "rewriting hashes in '…-haddock'; cross
    fingers", #1063).  The links to transitive dependencies' docs are now
    listed in each haddock derivation's `doc` output
    (`nix-support/haddock-links`).  Every haddock derivation is rebuilt
    once.

  * A blank line, or a comment that is not indented, inside a
    `source-repository-package` or `repository` stanza in `cabal.project`
    no longer ends the stanza (cabal skips such lines).  The fields after
    it (`tag`, `subdir`, `--sha256`, `url`, `secure`, ...) were dropped, so
    the project failed with a missing attribute or a plan for the wrong
    subdirectories.  For #1952.

  * The per-GHC attributes of a nix-tools toolset
    (`haskell-nix.nix-tools.ghc967` and the like) are removed.  They were
    deprecated in August 2023 (#2010), when nix-tools started being built
    with a single GHC; since then each one just returned the toolset it
    belonged to and printed a warning.  Use the toolset
    (`haskell-nix.nix-tools`) directly, or `nix-tools-set
    { compiler-nix-name = ...; }` to build nix-tools with a particular GHC.

  * A `source-repository-package` without a `--sha256` is now fetched with
    its git submodules (and without applying `export-ignore`), as
    `fetchgit` fetches it once a `--sha256` is added.  The `--sha256`
    haskell.nix suggests is worked out from that fetch, so for a
    repository with submodules the suggestion never matched, and the
    package was missing the submodules' files.  The submodules now have
    to be reachable when the project is evaluated.  For #1219.

  * When `cabal.project` names a package location that does not exist, a
    glob that matches nothing, or a directory with no `.cabal` file, the
    plan-nix build now asks whether it is a new package that git does not
    track yet: a flake or `cleanGit` source only has the files git
    tracks.  This changes every project's plan-nix derivation, so plans
    are made again once.  For #1047.

  * The v1 builder now runs the hsc2hs a cabal project's plan chose for
    a package that asks for one as a build tool (`build-tool-depends:
    hsc2hs:hsc2hs`, or the legacy `build-tools: hsc2hs`), as cabal
    v2-build does, instead of always the compiler's.  The exception is
    haskell.nix's patched hsc2hs (`usePatchedHsc2hs`), which every plan is
    offered and gets whenever its version suits: a native build still uses
    the compiler's in its place, and a cross build uses it as before.  So a
    project whose plan picks the patched hsc2hs is unchanged; one whose plan
    picks another (its constraints, `usePatchedHsc2hs = false`, or its own
    `active-repositories` without `haskell-nix-hsc2hs`) now builds that
    hsc2hs and uses it, natively and cross (except a Windows cross build
    and an hsc2hs older than 0.68.8, which has no `--via-asm`).  Stack
    projects are unchanged.
    For #1772.

  * A local `build-type: Configure` package (in the project, or a
    `source-repository-package`) whose source has `configure.ac` but no
    generated `configure` script now gets one: haskell.nix runs
    `autoreconf -fi` before configuring it, where it used to fail with
    "configure script not found".  This is the new
    `packages.<name>.package.autoreconf` option, which defaults to
    whether the source needs it (Hackage sdists ship `configure`, so other
    packages are unchanged).  Set it yourself where that cannot be worked
    out at evaluation time, such as a `source-repository-package` with a
    `--sha256`.  With `builderVersion = 2` it does not cover
    `source-repository-package`s, which cabal builds from an sdist that
    leaves out an unlisted `configure`.

  * Stack projects take hashes from their `stack.yaml.lock`.  An archive
    `extra-dep` without a `sha256` (or `# nix-sha256`, or `sha256map`
    entry) is fetched with the `sha256` the lock records for its URL, and
    a resolver given as a URL with the snapshot's `sha256` from the lock
    when `resolverSha256` is not set.  So under pure evaluation (flakes,
    Hydra) these no longer need a hash spelled out.  Git `extra-deps`
    still do: their lock entries hold a pantry tree key, not a hash Nix
    can check.  Also, with a resolver fetched by URL, `project.stack-nix`
    is no longer regenerated whenever any file of the project changes.

  * A `cabal.project` can use a local no-index repository (`repository`
    with `url: file+noindex:///...`, a directory of package tarballs).
    Pass the directory in with `inputMap`, keyed by the `url`; see
    "Local no-index repositories" in the source repository hashes
    tutorial.  It used to be treated as a Hackage-style repository
    (`00-index.tar.gz ... does not exist`), or, without an `inputMap`
    entry, cabal could not write its cache into the read-only `CABAL_DIR`
    and the solver saw none of its packages.

  * A `sha256map` entry now takes precedence over a `--sha256` comment in
    `cabal.project`, for both `source-repository-package` and
    `repository` stanzas.  A wrong hash in a `cabal.project` you cannot
    edit (one shipped on Hackage, or another project's) can now be
    corrected with `sha256map`; before, the comment always won.  For
    #2305.

## November 30, 2026

  * `stack-to-nix` has a `--prune-cache` flag.  The cache file
    (`.stack-to-nix.cache` by default) only ever grows, keeping the
    entries of git and archive dependencies long gone from the
    `stack.yaml`.  With `--prune-cache` it is rewritten to hold only the
    entries this `stack.yaml` used, so give any other `stack.yaml`
    sharing the cache file its own `--cache FILE`.  This needs the next
    nix-tools release: haskell.nix uses the pinned prebuilt one.

  * nix-tools' `plan-to-nix --full` and `stack-to-nix --full` (which
    haskell.nix runs for local packages) no longer write each component's
    `modules` list.  haskell.nix has not read it since the coverage report
    stopped using it (#1484), and it made the generated Nix, and so a
    materialized plan, change whenever a module was added or removed.  The
    `modules` component option is still accepted, so Nix generated by an
    older nix-tools evaluates as before.  This takes effect with the next
    nix-tools (and nix-tools-sh) release: a project that materializes its
    plan and sets `checkMaterialization = true` then has to update its
    materialized files once.  For #696.

## November 26, 2026

  * `ghc914-sh`'s boot libraries now have ordinary hashed unit ids
    (`base-4.22.1.0-<hash>` rather than `base-4.22.1.0`), both in the
    compiler's own package database and when a `-target` cross project
    builds them for its target.  They come from a package repository of
    GHC's boot packages instead of being listed as local packages, which
    made cabal name every unit above them after its package id.  `ghc`
    itself keeps its bare id (`ghc-9.14`): the compiler binary looks the
    library up by that id for plugins, on every target.  A plan whose build
    tool has a bare id (only possible for a tool depending on a local
    package under `inplace-builds: False`) is now an evaluation error
    rather than a tool rebuilt in every slice.  `v2-cabal-install` now
    pins stable-haskell/cabal `hkm/sh-merge3-ports`: haskell.nix's cabal
    changes rebased onto the current `stable-haskell/merge` (73d3ffda3),
    without the change that reused receipts of local packages.  The two
    wrapper compilers whose binary links a `ghc-internal` other than the
    one they build for (stage1 and the `-target` wrapper) no longer report
    it in `ghc --info`, so cabal does not pin `ghc-internal` to a unit
    their package databases can never have.  The new
    `v2-cabal-install` rebuilds every v2 slice once, the `ghc914-sh`
    compilers included.
  * A `ghc914-sh` cross project that sets its own
    `active-repositories` now has to list `ghc-boot-target:override` in
    it: the target's boot libraries come from that repository, and
    without it cabal can pick Hackage's `base`, `ghc-internal`, ... for
    the target instead.  See
    [Cross compilation](https://ican-group.github.io/haskell.nix/tutorials/cross-compilation.html#targets).

## November 25, 2026

  * A v2 `shellFor` for a stable-haskell (`ghc914-sh`) cross target now
    lets `cabal build` reuse the shell's prebuilt build-machine packages:
    a custom `Setup.hs`'s `setup-depends`, and build tools.  cabal
    compiles such a `Setup.hs` with the build compiler and runs it on the
    build machine, but it rebuilt all of those packages from source (and,
    without a build-machine linker in the shell, failed).  The shell's
    cabal store now has them under `build/<platform>/`, where cabal looks
    for build-machine packages, kept apart from the target's under
    `host/<platform>/`.  The shell also gives cabal the build machine's
    `pkg-config`.  `v2-cabal-install` moves to a stable-haskell cabal
    commit that stops it planning build-machine packages inplace (or, in
    slices, naming them after their package id) when the project builds
    a package of the same name for the target (`system-cxx-std-lib`).
    This rebuilds every v2 slice, the ghc914-sh compilers included,
    once.  For #1388.

## November 24, 2026

  * With `builderVersion = 2`, a cross-compiling `shellFor` (for
    instance `crossPlatforms = p: [ p.ghcjs ]`) whose packages have a
    custom `Setup.hs` now has its `cabal` compile that `Setup.hs` with the
    build compiler (the same GHC version, for the build machine), as the
    v2 slices already do.  The setup then runs on the build machine, and
    its `setup-depends` come from the shell's cabal store.  The shell's
    cabal used to compile it with the cross compiler, for the host: it
    rebuilt every non-boot `setup-depends` from Hackage (or failed
    offline), and only a ghcjs setup could run at all (under node).  The
    `<target>-cabal` wrapper passes `--with-build-compiler`,
    `--with-build-hc-pkg` and `--with-build-pkg-config` for this.  Shells
    without a custom setup in their dependencies, native shells and
    stable-haskell (`ghc914-sh`) shells are unchanged.  The v1 cross
    `cabal` wrapper (`<target>-cabal`) also passes `--with-hc-pkg`,
    without which cabal could not find the cross `ghc-pkg`.

  * ghcjs compilers (mainline GHC, `crossSystem = ghcjs`) are now built
    with alex 3.4.0.1 instead of 3.2.7.1.  The lexers alex 3.2.7.1
    generates read past the start of a table, which the JavaScript
    backend turns into `RangeError: Offset is outside the bounds of the
    DataView`: a ghcjs program could not lex any `.cabal` file with
    Cabal-syntax (a custom `Setup` compiled for ghcjs, as a v1 cross
    shell's `cabal` does, always failed its `configure`).  Other
    compilers are unchanged.

  * `shellFor` and `ghcWithPackages` (including on Stackage snapshots,
    `haskell-nix.snapshots."lts-…".ghcWithPackages`) no longer expose two
    copies of a package GHC ships when the plan builds it from source
    (every snapshot package, or a `constraints: text source`).  GHC's
    copy used to stay exposed next to the built one, so imports of its
    modules failed with "Ambiguous module name".  GHC's copy is now
    hidden; it stays in the package database for the other packages GHC
    ships that depend on it.

    Those packages are hidden too (for instance GHC's `parsec`, `Cabal`,
    `process` and `directory` once `text` or `bytestring` is rebuilt):
    exposed, they mixed with the built copy and failed with "Couldn't
    match type `Text' with `Text'".  Importing one of their modules now
    reports a hidden package instead.  Add the package to the shell (for
    `ghcWithPackages`, to the list) to get a copy built against the
    rebuilt packages, or pass `-package <name>` to use GHC's copy as
    before.
  * New project argument `hpack` chooses the hpack that turns
    `package.yaml` files into `.cabal` files for a cabal project with
    `supportHpack = true`, instead of the one in nix-tools.  It takes a
    version, such as `hpack = "0.38.1";`, other `haskell-nix.tool`
    arguments, or a derivation.  When it is set, it runs on the project
    source in a step of its own, and the `.cabal` files it writes are what
    plan-to-nix reads and what the packages are built with (the builders no
    longer run hpack for them), so plan and build agree.  Editing a source
    file does not re-plan the project unless a generated `.cabal` file
    changes.  Stack projects ignore it.  Projects that do not set it build
    exactly what they did before.
  * New `stackProject` option `gitExtraDepsLocal` (default `false`).  When
    set, the packages from the stack.yaml's git `extra-deps` get
    `package.isLocal` (but not `package.isProject`), the same as a
    `cabal.project` `source-repository-package`; git packages from a custom
    snapshot do not (they are told apart by url, commit and subdir, and a
    package whose source comes from a later snapshot entry of the same name
    stays non-local).  `selectLocalPackages`, and so `shellFor`'s default
    `packages`, then include them: the shell provides their dependencies
    (and those of their test suites and benchmarks) and leaves out the
    packages themselves and the packages that depend on them, for cabal to
    build from the source a `cabal.project` next to the stack.yaml points
    at.  `localPackages` module options apply to them too.  Without the
    option nothing changes.
  * A tool in `shellFor`'s `tools`, a project's `shell.tools`,
    `project.tools` or `haskell-nix.tool`/`tools` can now be a derivation,
    which is used as it is (with the default builder as well as with
    `builderVersion = 2`; `tools.hoogle` too).  `tools.cabal =
    "v2-cabal-install"` asks for haskell.nix's own cabal-install (the
    same derivation as `project.v2-cabal-install`) for the project's
    `evalSystem`, in shells of either builder and in a project's `shell`
    argument.  It gives a default-builder shell a cabal-install that can
    reuse the shell's pre-built packages for dependencies on public
    sub-libraries (`build-depends: pkg:sublib`).  The cabal-install from
    Hackage cannot, and rebuilds such packages from source
    (haskell/cabal#6039).  See "Why does `cabal build` in my shell
    rebuild a dependency that has public sub-libraries?" in
    `docs/troubleshooting.md`.

  * A tool given both in a project's `shell.tools` and in `shellFor`'s
    `tools` is now merged by these rules: `"latest"` and `{}` give way to
    any other definition; a derivation wins over a version or module
    spec (with a warning when that discards a pin); two different
    derivations or two different version strings are an error (use
    `lib.mkForce` to pick one).  Two version strings used to be
    concatenated, and a string and a derivation could not be merged at
    all.
  * With `builderVersion = 2`, the `doCoverage` module option on its own
    no longer fails silently.  v2 builds only produce coverage when it is
    in the plan, i.e. `coverage: True` in `cabal.project` or
    `cabalProjectLocal`, so `coverageReport` / `projectCoverageReport` now
    fail with a message saying what to add instead of producing an empty
    report (for libraries and for the test suites whose checks they run),
    and instantiating such a component of a local package prints the same
    message as a warning.  Dependencies are flagged
    (`coverageIgnored`) but not warned about.
  * The flake's coverage jobs (`flake.doCoverage`,
    `haskellLib.projectCoverageCiJobs`) work again.
    * With `builderVersion = 2` (read from the coverage project, so a
      `coverageProjectModule` that sets it counts) they add
      `package <name>\n  coverage: True` for the selected packages to
      `cabalProjectLocal`; before, their reports were empty.  To leave a
      package out, put `package <name>\n  coverage: False` in
      `coverageProjectModule`'s `cabalProjectLocal`, or narrow the
      package selector.
    * With `builderVersion = 1` their `doCoverage` no longer conflicts with
      the global `doCoverage` default ("conflicting definition values").
      To leave a package out, set its `doCoverage = false` with a plain
      definition (or `mkForce`): a `mkDefault` has the same priority as the
      project-wide default and loses to the jobs' setting.  This also makes
      `projectCoverageCiJobs` work for stack projects.
    * They leave out the compiler's boot packages even when the selector
      picks them.  A stable-haskell cross compiler (ghc914-sh for a cross
      target) builds `rts`, `ghc-internal`, `base`, ... from source as local
      packages, so `selectProjectPackages` returns them too, and coverage on
      `ghc-internal` panics GHC.
  * New `project.projectHaddock`: the haddock docs of all the project's own
    libraries and sub-libraries in one directory (`share/doc/<name>/html`)
    with a combined contents page and index, like `cabal haddock-project`.
    It reuses the components' `.doc` outputs.  Links between the project's
    packages are relative, so that part can be published as it is; links to
    dependencies still point at their docs in the store.

  * `builderVersion = 2` doc slices (`.doc` with `documentation: True`)
    register their docs' real store paths in `haddock-interfaces` and
    `haddock-html`.  Links to a dependency's docs now point at the
    dependency's own `.doc` slice; they pointed into the consumer's copy of
    it, which the consumer deletes, so every such link was broken.  A
    sub-library's interface is now found too (its fields pointed one
    directory too high), so a library's docs link to its sub-libraries'
    docs.  A doc slice also drops the plain twin of each dependency that
    comes in with its own `.doc` slice: which of the two the solver took
    depended on their unit-id hashes, so on some platforms haddock linked
    to the plain twin's (missing) docs.  This rebuilds the doc slices of
    projects that set `documentation: True`; nothing else.

  * New docs page, Project options: every argument of `cabalProject'`,
    `stackProject'` and `project'`, and of their `shell` and `flake`
    submodules, with its type, default and description.  It is generated
    from the modules, like the Module options page.  Options that had no
    description now have one.  The Module options page now lists the
    package options once (as `packages.<name>.*`), not once for each
    package that a built-in module configures, and lists the component
    options under `components.library` only.

  * New flake-parts module, `haskellNix.flakeModules.default` (see
    "Using flake-parts" in the docs).  `perSystem.haskellNix.projects.<name>`
    takes the arguments of `project'`, and the projects' packages, apps,
    checks, dev shells, `hydraJobs` and `ciJobs` become the flake's (the
    `default` project's under their own names, the others' with
    `<name>:` in front).  `perSystem.haskellNix.hydraJobs` adds more
    jobs.  The flake template (`nix flake init --template
    github:ican-group/haskell.nix`) and `hix init` now write a flake-parts
    `flake.nix`, which also no longer needs its own `nixpkgs` and
    `nixpkgs-2605` inputs.  Existing `flake.nix` files are unaffected.

  * Every option on the Module options page now has a description (the
    package, component and package-set options), saying when
    `builderVersion = 2` ignores it.  Options that are only plumbing
    between haskell.nix's own modules (the plan data, settings copied from
    the project, the Hackage index) are marked internal and left off the
    page.

  * `builderVersion = 2` shells now make cabal's cache directory for the
    local `haskell-nix-hsc2hs` package repository that their
    `cabal.project.local` names.  cabal does not make it itself, so in a
    home that had not used it before, `cabal update` and `cabal build`
    failed with `.../packages/haskell-nix-hsc2hs/hackage-security-lock:
    openFile: does not exist`.

  * Stack projects can use archive `extra-deps` (and custom snapshot
    `packages`): `archive:` or the older `url:` entries (with `subdirs`,
    pantry's `sha256` of the archive or a `# nix-sha256` of the unpacked
    tree) and bare `http(s)` URLs.  They used to stop `stack-repos` with
    `key "git" not found`, and a bare URL was taken for a local directory.
    This needs the next nix-tools release: until haskell.nix pins it, the
    pinned `stack-repos` and `stack-to-nix` still reject them.  See
    "Archives" in the source repository hashes tutorial.

## November 20, 2026

  * `source-repository-package`s with an ssh location (`ssh://...`,
    `git+ssh://...`, `ssh+git://...` or `[user@]host:path`) are now
    fetched with `builtins.fetchGit`, which runs as you and uses your ssh
    agent and config, so private repositories work.  They used to go to
    `fetchgit` whenever a `--sha256` was given, and its build sandbox has
    no `ssh` ("error: cannot run ssh").  Submodules are included.  A
    `--sha256` is optional; one that is given is checked and gives the
    source `fetchgit`'s store path.  `tag` may also be a tag, branch or
    abbreviated hash (outside pure evaluation).  An scp-like location is
    fetched as `ssh://[user@]host/path`.  Evaluation needs ssh access (or
    Nix's fetcher cache): the source is no longer a fixed-output derivation
    a binary cache could provide, and restricted evaluation (Hydra,
    non-flake) refuses ssh fetches.  Use `inputMap` for those.  See
    `docs/tutorials/source-repository-hashes.md`.
  * `project.flake` (`haskellLib.mkFlake`) no longer builds, in `ciJobs`
    and `hydraJobs`, a sub-library that only components left out of the
    build use, such as a private library used only by test suites when the
    plan disables them (`configureArgs = "--disable-tests"`) or by a
    component that is not buildable, or only by another such sub-library.
    cabal still plans such a sub-library, but nothing that is built needs
    it.  It stays in the flake's `packages` (so
    `nix build .#pkg:lib:sublib` works), and a sub-library that nothing
    uses at all is still built, since it may be a public one.  Stack
    projects leave nothing out.  Set `flake.ciSkip = [];` in the project
    (or pass `ciSkip = [];` to `project.flake`) to build them all.
  * The flake template (`nix flake init --template github:ican-group/haskell.nix`)
    and `hix init` now list `https://cache.zw3rk.com` (key
    `loony-tools:pr9m4BkM/5/eSTZlkQyRt57Jz7OMBxNSUiMC4FkcNfk=`) next to
    `https://cache.iog.io` in their `nixConfig`.  It holds every compiler
    `haskell.nix` CI tests; `cache.iog.io` only has the ones IOG uses.  The
    getting started guide's binary cache section covers both caches, and a
    new "Caching your project's builds" page explains how to push a
    project's evaluation-time builds (`plan-nix`, `roots`) along with its
    packages.

## November 19, 2026

  * New `projectPackages` and `localPackages` module options set package
    options for all of the project's own packages (`package.isProject`) or
    all local packages (`package.isLocal`, which also includes
    `source-repository-package`s) without listing them, for instance
    `modules = [{ projectPackages.ghcOptions = [ "-Werror" ]; }]` to use
    `-Werror` only in Nix builds.  See the Modules section of
    `docs/reference/library.md`.
  * Each package now has an `sdist` attribute
    (`project.hsPkgs.<pkg>.sdist`), the tarball `cabal sdist` makes for
    it.  It needs no compiler and no dependencies, and fails if the
    `.cabal` file lists a file that is not in the source.
  * `project.flake` (and `haskellLib.mkFlake`) now adds `packages.default`
    and `apps.default` when the project directory (the one holding
    `cabal.project` or `stack.yaml`) is itself a package's directory, so
    a bare `nix build` or `nix run` works, taking its target from the
    same package a bare `cabal build` or `cabal run` would.
    `packages.default` is that package's executable when it has exactly
    one, and otherwise its library; `apps.default` is that executable.
    Nothing is added when there is no such package or no single choice,
    nor to cross or variant (prefixed) flakes.  A `default` passed in
    `packages` or `apps` wins.  To turn it off set `flake.doDefaults =
    false` (or pass `doDefaults = false`, `defaultPackage = null` or
    `defaultApp = null` to `haskellLib.mkFlake`).  `ciJobs` and
    `hydraJobs` do not get a second copy of the component.
  * Local files a `cabal.project` (or `cabalProjectLocal`) pulls in with
    `import:` are now kept in the source used to compute the plan, whatever
    their names, and so are the files they import in turn.  Before only
    `.cabal` and `package.yaml` files were kept, so cabal failed with
    `withBinaryFile: does not exist` for the imported file.  Projects
    without local imports get the same plan as before.  Imported files are
    used as they are, so a `source-repository-package` or `repository`
    stanza in one is reported as an error (move it to the project file or
    `cabalProjectLocal`, where `sha256map`/`inputMap` apply).
  * New component option `generateOptparseApplicativeCompletions` (and
    `haskellLib.addOptparseApplicativeCompletions`) installs bash, zsh and
    fish completion scripts for an exe built with optparse-applicative:

        packages.my-pkg.components.exes.my-exe.generateOptparseApplicativeCompletions = true;

    The scripts are made in a separate derivation that links to the exe,
    so this does not rebuild it, and are installed with nixpkgs'
    `installShellCompletion`.  When cross compiling the exe runs under
    the component's `testWrapper` (emulator); without one the exe is left
    without completions.  Set it per exe or per package, not project-wide
    (that would include build tools such as `alex`).
  * `shellFor` now includes the libraries of the project's `extra-packages`
    in the shell's package db.  They are in the plan, but nothing depends
    on them, so `cabal build` never builds them and an `exactDeps = true`
    shell could not use them at all.  Set `includeExtraPackages = false`
    to leave them out.  Under `builderVersion = 2` they are added to the
    shell's composed cabal store.
  * A `builderVersion = 2` shell with `exposePackagesVia = "ghc-pkg"` no
    longer fails to build when every dependency is a boot package (the
    composed store has no package db; an empty one is used).

## November 8, 2026

  * A v2 slice's pkg-config table now holds only the names declared by the
    packages its solver can meet (its own, its staged build-tool and
    metadata sources, and its dep slices'), instead of the whole nixpkgs
    mapping.  A change to a mapping entry, such as an overlay adding to
    `haskell-nix.extraPkgconfigMappings`, now rebuilds only the slices
    whose closure declares that name.  Previously every slice changed
    with any mapping, so no v2 slice Hydra built (CI adds a `libsodium`
    mapping) matched a user's evaluation, and none could be substituted.
    Now only slices that use a remapped name differ, and those really are
    different builds (under CI's overlay, slices that use `libsodium` are
    built against `libsodium-18`).
  * v1 components and setups no longer carry the mapping's metadata in
    their pkg-config wrapper (`cabalPkgConfigWrapperReal`).
    `cabalPkgConfigWrapper` keeps the whole map and is now used only by
    the v2 shell; overriding it no longer affects component builds.
  * Every v2 slice, and every v1 component or setup with
    `pkgconfig-depends`, rebuilds once.

## November 5, 2026

`builderVersion = 2` and the stable-haskell GHCs:

  * The v2 builder's cabal-install (`haskell-nix.v2-cabal-install`) and
    the fork nix-tools that make v2 plans (`nix-tools-unchecked-sh`) now
    come from stable-haskell's `merge` branch, cabal-install 3.19.0.0.
    UnitIds change, so every slice rebuilds once.
  * That cabal uses the normal cabal store rather than a project-local
    `dist-newstyle/store`, so the v2 shell now seeds the store `cabal path
    --store-dir` reports (usually `~/.cabal/store`).
    `haskell-nix-cabal-store-sync` takes that store dir, not a build dir,
    as its optional argument.

## October 25, 2026

  * Removed the `haskell-nix` knobs `emulatorNativeBuilderPackages` and
    `emulatorNativeBuilderTH`.  Template Haskell slices, the `base` and
    `th-orphans` slices and the native GHC 9.14 library no longer get
    `emulatorSystemFeatures`: built on emulated (`nix-linux-builder`)
    hosts they all passed.  `emulatorSystemFeatures` now applies only to
    checks for hosts matching `emulatorNativeBuilderCheck`, by default
    32-bit x86 Linux, whose exes cannot run under Rosetta.
    `usesTemplateHaskell` stays: it still selects `-fexternal-interpreter`
    for dynamically linked musl hosts.

## October 22, 2026

haskell.nix, hackage.nix and stackage.nix have moved from
`github:input-output-hk` to `github:ican-group`.  The old URLs keep
working through GitHub's redirect, but projects whose `flake.lock`,
`nix/sources.json` (niv) or `npins/sources.json` still name the old owner
for `haskell.nix`, `hackage.nix` or `stackage.nix` now get an evaluation
warning listing those pins and how to fix each one.  Set
`silenceOrgMoveWarning = true;` in the project to hide it.

To move a project, change `input-output-hk` to `ican-group` in its pins
(eg. `inputs.haskellNix.url = "github:ican-group/haskell.nix";`) and
update the lock.

haskell.nix's own references use the new owner too, including the ones
it hands to users: the `hix init` and `haskell-nix` flake templates, the
`hix` project boilerplate, the `fetchTarball` default in nix-tools'
generated `default.nix` (from the next nix-tools release), and the
documentation, now at <https://ican-group.github.io/haskell.nix/>.

## October 16, 2026

New compiler: `ghc914-sh`, GHC 9.14 from the stable-haskell fork, built
with the stable-haskell Makefile rather than hadrian, and its boot
libraries built by haskell.nix's v2 builder.  Projects using it get
`builderVersion = 2` by default (v1 cannot build against the fork's boot
packages).  It ships no shared libraries (`enableShared = false`), no
haddock for cross targets and no DWARF build, and the tests that need
those are skipped for it.

Breaking changes around the eval platform (the platform `cabal` /
`nix-tools` run on during plan construction).  Everything that used to
take a nixpkgs for this now takes a system string, `evalSystem`, and
reuses one memoised nixpkgs per system:

  * The project option `evalPackages` is deprecated: set
    `evalSystem = "<system>"` instead.  Setting `evalPackages` still works
    for now (its system becomes the eval system) but warns.
  * `haskell-nix.tool'` / `tools'` take an `evalSystem` string as their
    first argument.  A nixpkgs is still accepted, with a warning.
  * `haskell-nix.roots` takes `evalSystem`; its `evalPackages` argument is
    still accepted, with a warning.
  * The compiler override argument `ghcEvalPackages` is gone.  Compilers
    now carry memoised per-eval-system variants: select
    `ghc.evalWith.${evalSystem}` (or `ghc.override { evalSystem = ...; }`).
  * `haskellLib.isNativeMusl` no longer classifies darwin → linux-musl
    (same CPU architecture) as *native* musl; it now additionally requires
    the build platform to be Linux, so those darwin-hosted builds take the
    cross-compilation path.

`haskell-nix.roots` (and `p.roots`) now also link the plan-nix
derivations behind the compiler (hadrian, or stage1/stage2 for the
stable-haskell GHCs; `hadrian-plan` is now `plan-hadrian`), the
iserv-proxy projects, the v2 builder's `cabal-install`, and the eval-time
dummy ghc/ghc-pkg pair — each for the build system and, when
`evalSystem` differs, an `-eval` twin.  Building `roots` in CI therefore
caches everything a later evaluation needs to realise via IFD, so
evaluators (e.g. hydra's) substitute the plans instead of building them
mid-eval.

`builderVersion = 2`:

  * Slices are now built with the stable-haskell fork of cabal-install
    (3.17.0.1, `haskell-nix.v2-cabal-install`) for every compiler, not
    mainline 3.16.1.0, and v2 projects' plans are made with the matching
    fork nix-tools (`nix-tools-unchecked-sh`), so the plan's UnitIds are
    the ones the slices compute.  UnitIds change, so every slice rebuilds
    once.  v1 projects' plans are unchanged.
  * That cabal keeps a project-local store, `dist-newstyle/store`, and the
    v2 shell now seeds it there (under the project root, found as cabal
    finds it) rather than `~/.cabal/store`.  The shell's generated
    `cabal.project.local` also goes to the project root, and names the
    build compiler, without which the fork cabal resolves its build stage
    (`base` and all) from hackage.
  * `shellFor`'s `tools.cabal = "latest"` now means the slice builder's
    cabal-install, like `{}` already did: the newest one on hackage cannot
    reuse the slices.  The same derivation is `project.v2-cabal-install`,
    for shells not built with `shellFor`.

Cross compilation:

  * New component option `usesTemplateHaskell`, and new `haskell-nix`
    knobs `emulatorSystemFeatures`, `emulatorNativeBuilderPackages`,
    `emulatorNativeBuilderCheck` and `emulatorNativeBuilderTH` (plus
    `haskellLib.emulatorRunAttrs`), for build farms that need to keep
    emulator-run derivations (TH splices, test runs) off builders where
    the emulator is itself emulated.  `emulatorSystemFeatures` is empty
    by default, which turns the whole mechanism off.
  * x86_64-linux cross builds use a user-mode-only qemu (9.1 – 11) with a
    patch for running under Rosetta, and the iserv-proxy input now
    follows `stable-haskell/iserv-proxy`.
  * New `hyper-linux` flake input (`pkgs.hyper-linux`): on Apple Silicon
    it is the emulator for darwin → linux cross builds, running Template
    Haskell splices and cross-built test exes, where qemu-user does not
    exist.
  * The linux-cross and mingw test wrappers now quote their arguments
    (`"$@"`), so arguments containing spaces reach the test exe intact.

## August 17, 2026

`builderVersion = 2`: `shellFor`'s `tools.cabal` now defaults to the same
cabal-install the slice builder uses, instead of solving for the newest one
in the project's hackage index.

A UnitId is a hash of cabal-install's own rendering of a package's build
inputs, so two cabal-install versions give the same package two different
UnitIds.  When the shell's `cabal` was not the one that built the slices it
missed every unit in the composed cabal store and rebuilt the whole
dependency tree from source — no error, just a shell that had quietly
stopped doing the one thing it exists for.  That is what happened when
cabal-install 3.18.1.0 reached hackage on August 15 while the slice builder
stayed pinned to 3.16.1.0.

Only projects that ask for `shell.tools.cabal` are affected, and only when
they do not pin a version.  An explicit pin still wins; you now get a
warning when it isn't the version the slices were built with.

The flakes we hand to users keep working on x86_64-darwin.  `hix init`, the
`haskell-nix` flake template, the boilerplate behind `hix
develop`/`build`/`run`, and the getting-started-flakes tutorial all follow
`nixpkgs-unstable`, and nixpkgs 26.11 dropped that platform.  Because
`flake-utils`' `eachSystem` evaluates every listed system in order to
collect its output names, the one unimportable system broke `nix develop`
and `nix build` on *all* of them — not just on Intel macOS.  Generated
flakes now take a `nixpkgs-2605` input and import it for x86_64-darwin
only, the same per-system selection haskell.nix's own `flake.nix` and
`ci.nix` already make.

## June 12, 2026

`builderVersion = 2`: test `checks` now run with more of the environment
`cabal v2-test` would provide, so tests that read their package's data,
read source-relative files, or spawn build-tool executables work.

The v2 check runs the installed test binary directly (rather than via
`cabal v2-test`) in an empty directory with only the runtime libs on PATH,
so `lib/check.nix` now additionally:

  * sets each installed package's `<pkg>_datadir` (the env var Cabal's
    `Paths_<pkg>` consults) at the `share` dir the slice stages under
    `$out/store/ghc-*/<unit>/share`, so `getDataFileName` finds
    `data-files` (the compiled-in datadir points at an ephemeral
    build-time `cabal` dir);
  * puts the component's `build-tool-depends` (`executableToolDepends`,
    including same-package exes a test spawns) on `PATH`; and
  * runs the test from a writable copy of the package source subdir, so
    tests that read source-relative files (golden files / fixtures) find
    them — mirroring v1, which unpacks `src` and `cd`s into it.

All three happen before `preCheck`, so a project's own `preCheck` can
still override them.

## June 9, 2026

Derivations in the pkgconf → nixpkgs map (`lib/pkgconf-nixpkgs-map.nix`)
may now carry a `pc-version` attribute, which `allPkgConfigWrapper`
reports for `pkg-config --modversion` in preference to the derivation
`.version`.

This fixes a `builderVersion = 2` UnitId fork for packages whose `.pc`
`Version:` field differs from the nixpkgs derivation `.version`.  The
motivating case is `systemd`: `libsystemd.pc` reports only the major
version (e.g. `258` / `259`) while the derivation `.version` carries a
patch component (`258.5` / `259.3`).  plan-to-nix's `allPkgConfigWrapper`
reported the `.version`, while the real `pkg-config` a v2 build slice runs
reports the `.pc` value; cabal folds the resolved pkgconfig-dep version
into `pkgHashPkgConfigDeps`, so a `pkgconfig-depends`-using package (e.g.
`libsystemd-journal`) got a different UnitId in the slice than plan-nix
recorded, failing the slice's expected-package check.

`systemd` is now overridden to set `pc-version` to its major version
(matching the `.pc`).  The `pkgconf-pc-version` test verifies that every
`pc-version` package agrees with what the real `pkg-config --modversion`
returns.

## May 23, 2026

**Breaking change:** `cabalProjectLocal` and `cabalProjectFreeze`
no longer auto-load `cabal.project.local` / `cabal.project.freeze`
from the project source.  The option types are now `lines`
(default `""`) instead of `nullOr lines` with a `readFile`-based
default.

Projects that relied on the implicit `readFile` behaviour should
set the option explicitly:

```nix
haskell-nix.cabalProject {
  src = ./.;
  cabalProjectLocal = builtins.readFile ./cabal.project.local;
  cabalProjectFreeze = builtins.readFile ./cabal.project.freeze;
  # ...
}
```

Reasons for the change:

  * The implicit IFD-based default forced every project that
    didn't want it (notably internal `hadrian` and
    `ghc-extra-projects` builds) to set `cabalProjectLocal = null`
    explicitly just to suppress the read.
  * The `nullOr lines` type prevented haskell.nix from merging
    project-level `cabalProjectLocal` content (`mkBefore` /
    `mkAfter`) with explicit user values, which the new
    platform-conditional defaults below rely on.

Platform-conditional defaults are now injected into every cabal
project's `cabalProjectLocal`:

  * **musl host** — `package * \n executable-static: True`.
    comp-builder already adds `--ghc-option=-optl=-static` at
    build time; this surfaces the toggle in cabal.project so
    plan-to-nix records `--enable-executable-static` for every
    unit.  Observable build behaviour is unchanged.
  * **x86_64-darwin host** — `package * \n library-for-ghci: True`.
    Mirrors what comp-builder passes for `!ghcjs && !wasm && !android`,
    so plan-nix's recorded UnitIds match the artefacts.
  * **android host** — `package * \n ghc-options: -optl-static -optl-ldl`
    (plus `-optl-no-pie` on aarch32).  Mirrors the
    `setupBuildFlags` overrides previously applied only by
    `lib/check.nix`'s test-exe re-wrap.
  * **wasm GHC ≥ 9.12** — `package * \n shared: True`.  Wasm's RTS
    linker only loads `.so` files; `--disable-shared` (the cabal
    default) would force a `.a`-only install that TH-eval can't
    load.

These directives sit at `mkBefore` priority so a project's own
`cabalProjectLocal` overrides them if needed.

**Cache impact:** plan-nix hashes will change for affected
platforms on the next CI run — a one-time rebuild wave.

To opt out of a specific default, override it in your project's
`cabalProjectLocal`:

```nix
cabalProjectLocal = ''
  package *
    executable-static: False
'';
```

The post-plan `packages.ghc.src` override that
`modules/configuration-nix.nix` used to apply unconditionally is
now opt-in via the new project-level `useLocalGhcLib` option.

If your project depends on / constrains the `ghc` package (e.g.
uses `ghc-lib-reinstallable` or pins `lib:ghc`), add
`useLocalGhcLib = true` to your project arguments:

```nix
haskell-nix.cabalProject {
  # ...
  useLocalGhcLib = true;
}
```

For cabal projects this injects a `source-repository-package`
block into `cabalProjectLocal` that points at the configured GHC
tree.  For stack projects it re-applies the previous
`packages.ghc.src` post-plan override.

Symptoms when the flag is needed but not set: the planner fails
because it can't satisfy a `ghc ==<version>` constraint against
the boot package set, or `lib:ghc` is rejected with
`allow-boot-library-installs` errors.

## Mar 24, 2026

GHC options set in `cabal.project` files (via `package` or
`program-options` stanzas) are now automatically picked up from
`plan.json` and applied during builds.

Previously, `ghc-options` specified in a `cabal.project` file like:

```
package my-package
  ghc-options: -DSOME_FLAG
```

were silently ignored by Haskell.nix.  Users had to duplicate them
in a `modules` setting:

```nix
modules = [{
  packages.my-package.ghcOptions = ["-DSOME_FLAG"];
}];
```

This is no longer necessary.  The `configure-args` added to `plan.json`
by `nix-tools` (PR #2484) are now parsed, and `--ghc-option` /
`--ghcjs-option` entries are extracted and applied automatically.

If you were already setting `ghcOptions` in `modules` to work around
this limitation, the options will be applied twice (once from
`plan.json`, once from `modules`).  This is harmless for most flags
but you may want to remove the redundant `modules` entry.

## Jul 3, 2025

Some time ago the behavior of `shellFor` changed so that the arguments
are now checked against `modules/shell.nix`.  This was done as part of a fix
for bugs in the way `shellFor` arguments and project `shell` arguments
interacted (both are now `modules` and the normal module merge rules apply).

This means it is no longer possible to pass arbitrarily named arguments
to `shellFor` in order to set environment variables.

Instead of:

```
p.shellFor {
  FOO = "bar";
}
```

Use:

```
p.shellFor {
  shellHook = ''
    export FOO="bar"
  '';
}
```

or

```
(p.shellFor {}).overrideAttrs {
   FOO = "bar";
}
```

## Jan 29, 2025

Removed GHC <9.6 from CI.

The latest `nixpkgs-unstable` caused problems with
  * GHC 8.10.7
  * GHC 9.6.6 mingwW64 (ucrt64 works still as does mingwW64
    with newer GHC versions)

## Sep 17, 2024

Cabal projects now use the more granular Unit IDs from plan.json
to identify packages.  This allows for different versions of a
package to be used when building `built-tool-depends` and setup
dependencies.

Overrides in the `modules` argument apply to all versions of
the package.  However to make this work we needed to make
each `packages.somepackage` an option (instead of using an
`attrsOf` the submodule type).

It is now an error to override a package that is not in the
plan.  This can be a problem if different GHC versions, target
platforms, or cabal flag settings cause the package to be
excluded from the plan.  Adding `package-keys` can tell
haskell.nix to include the option anyway:

```
  modules = [{
    # Tell haskell.nix that `somepackage` may exist.
    package-keys = ["somepackage"];
    # Now the following will not cause an error even
    # if `somepackage` is not in the plan
    packages.somepackage.flags.someflag = true;
  }];
```

There is a helper function you can use to add `package-keys`
for all of the `builtins.attrNames` of `packages`:

```
  modules = [(pkgs.haskell-nix.haskellLib.addPackageKeys {
    packages.somepackage.flags.someflag = true;
  })];
```

Do not use the module's `pkgs` arg to look `addPackageKeys` up
though or it will result an `infinite recursion` error.

Code that uses `options.packages` will also need to be updated.
For instance the following code that uses `options.packages`
to set `--Werror` for local packages:

```
  ({ lib, ... }: {
    options.packages = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule (
        { config, lib, ... }:
        lib.mkIf config.package.isLocal
        {
          configureFlags = [ "--ghc-option=-Werror"];
        }
      ));
    };
  })
```

Now needs to do it for each of the entry in `config.package-keys`
instead of using `attrsOf`:

```
  ({ config, lib, ... }: {
    options.packages = lib.genAttrs config.package-keys (_:
      lib.mkOption {
        type = lib.types.submodule (
          { config, lib, ... }:
          lib.mkIf config.package.isLocal
          {
            configureFlags = [ "--ghc-option=-Werror"];
          }
        );
      });
  })
```

## Jun 5, 2024

Haskell.nix now respects the `pre-existing` packages selected
by the cabal planner.  The selection made by the planner
is used to set `nonReinstallablePkgs`.

Instead setting `nonReinstallablePkgs` and `reinstallableLibGhc`
haskell.nix projects should add `constraints` to the cabal project.

For instance to force the use of the `pre-exising` `text`
package add:

```
  constraints: text installed
```

To make sure `text` is reinstalled use:

```
  constraints: text source
```

The `pre-existing` `ghc` will now be used by default as
that is what `cabal` will choose (haskell.nix used to choose
`reinstallableLibGhc=true` by default).

To allow cabal to choose reinstalling `ghc` add:

```
  allow-boot-library-installs: True
```

To force cabal to choose reinstalling:

```
  constraints: ghc source
  allow-boot-library-installs: True
```

It may also need `allow-newer: ghc:Cabal`

## Mar 27, 2023

Haskell.nix will no longer parse the `cabal.project` file to
determine the `index-state`. This decision was made due to
the function's inability to handle more than one `index-state`
or a qualified `index-state` as the first `index-state`
field in the file.

As a result, there will be some drawbacks:

* There will no longer be a warning in the trace output
  if an index state is not found.

* Even if the `index-state:` in the `cabal.project` has not changed,
  the plan will be recomputed when hackage.nix is bumped. However, this
  is not expected to be a problem since plan recomputations are typically
  quick.

* `project.index-state` cannot be used to obtain the found `index-state`.
  However, the parse function is still available if required
  (haskell-nix.haskellLib.parseIndexState).  

## Jul 27, 2022
* Removed reliance on `builtins.currentSystem`.  It was used it to provide
  `pkgs.evalPackages` via an overlay that it used to run derivations
  used in imports from derivation (IFDs).

  These derivations are now run on `buildPackages` by default.

  Passsing `evalPackages` to a project function will change where all the
  derivations used in IFDs are run for that project (including shell tools):
    evalPackages = import nixpkgs haskellNix.nixpkgsArgs;

  Passing `evalSystem` instead will use create a suitable `nixpkgs` using `pkgs.path`
  and `pkgs.overlay`:
    evalSystem = "x86_64-linux";
  or
    evalSystem = builtins.currentSystem;

  The `haskellLib.cleanGit` function is also affected by this change.  If you are cross
  compiling and using `cleanGit` you should probably do something like:
    pkgs = import nixpkgs haskellNix.nixpkgsArgs;
    evalPackages = import nixpkgs (haskellNix.nixpkgsArgs // { system = evalSystem; });
    p = pkgs.pkgsCross.mingwW64.haskell-nix.cabalProject {
      inherit evalPackages;
      src = evalPackages.haskell-nix.haskellLib.cleanGit { src = ./.; };
    };

## Feb 16, 2022
* Removed lookupSha256 argument from project functions.
  Pass a `sha256map` instead.
* Added better support for `repository` in `cabal.project`.  These
  blocks should now work without the need for passing `extra-hackages` and
  `extra-hackage-tarballs`.

## Aug 6, 2021
* Included dependencies of haskell.nix that were tracked in `nix/sources.json`
  as flake inputs (`flake.lock` replaces `nix/sources.json`).
* Uses `flake-compat` to continue to provide a compatible interface for non
  flake projects.

## Jul 23, 2021
* `source-repository-package` references in `cabal.project` files are now
  left as a `source-repository-package` when calculating the the `plan-nix` for
  `cabalProject` based functions.
  This makes haskell.nix match the behaviour of `cabal` better.
  Materialized files for projects that use `source-repository-package`
  references will need to be updated.
* Only planned components are included in a haskell.nix cabal project.
  If cabal solver does not include the component in the `plan.json` file it
  will not be present in `hsPkgs.pkg.components`.
* When the same package occurs more than once in a plan.json file
  the latest version is picked by haskell.nix.

## Apr 8, 2021
* Project arguments are now validated with the Nix module system.
  If unexpected argments are passed to a project function this may now
  result in an error.

## Feb 22, 2021
* Add `.dwarf` to build any component with DWARF dubug info on linux
  (ghc >=8.10.2).
* Pass `enableDWARF` to `shellFor` for to get a shell where all the
  components are the `.dwarf` ones.

## Feb 18, 2021
* `ghcOptions` has been moved from package and is now a list of strings.
    old: packages.x.package.ghcOptions = "someGHCoption";
    new: packages.x.ghcOptions = ["someGHCoption"];
  To specify ghcOptions for all packages:
    ghcOptions = ["someGHCoption"];
  For a single component:
    packages.x.compoents.library.ghcOptions = ["someGHCoption"];

## Feb 8, 2021
* Removed older versions of haskell-language-server from custom-tools
  (0.8.0 is in hackage so we can still get that version).

## Jan 14, 2021
* Added support for cross package refs (with a project).  Relative
  directory references between packages within a project should now
  work.
* Added `includeSiblings` to `cleanSourceWith`.  When `true` it
  prevents the `subDir` arg from causing filtering of other directories.
* Added `keepGitDir` to `cleanGit` to allow `.git` directory to be kept
  (useful for components that use the `githash` package).

## Nov 26, 2020
* Renamed `otherShells` arg for `shellFor` to `inputsFrom

## Nov 25, 2020
* The `shellFor` `makeConfigFiles` `ghcWithHoogle` and `ghcWithPackages`
  functions have been removed from `project.hsPkgs`.  Instead access
  them from `project` itself (e.g. change `p.hsPkgs.shellFor` to `p.shellFor`).
* The reflex-platform like `project.shells.ghc` has been removed.
  If needed, add something like `p // { shells.ghc = p.shellFor {} }`
  to `shell.nix`.

## Nov 24, 2020
* Added `${targetPrefix}cabal` wrapper script for running cross
  compilers in `shellFor`.
* `otherShells` arg added to `shellFor`.

## Oct 31, 2020
* Passing `tools.hoogle` to `shellFor` with a value suitable for `haskel-nix.tool` will
  use the specified `hoogle` inside `shellFor`. This allows for materialization
  of `hoogle`.

## Oct 28, 2020
* Passing `compiler-nix-name` to project functions for `stack.yaml`
  based projects now overrides the compiler used (was ignored before).

## Sep 8, 2020
* Added the ability to generate coverage reports for packages and
  projects.
* Added the `doCoverage` module option that allows users to choose
  packages to enable coverage for.
* Added a `doCoverage` flag to the component builder that outputs HPC
  information when coverage is enabled.
* Added test for coverage.

## July 21, 2020
* Removed `components.all`, use `symlinkJoin` on components.exes or
 `shellFor` if you need a shell.
* Added `components` argument to `shellFor`.

## July 21, 2020
* Added GHC 8.8.4 and replaced 8.8.3 in tests and as the ghc
  used to build nix-tools for stack projects.

## July 20, 2020
* Changed `haskell-nix.roots` and `p.roots` to single derivations.

## July 8, 2020
* Removed `sources.nixpkgs-default`, use `sources.nixpkgs` instead.
* Removed `./nixpkgs` directory, use  `(import ./. {}).sources`
  or `./nix/sources.nix` instead.
* Removes V1 interface for details on how to fix old code see:
    https://github.com/ican-group/haskell.nix/issues/709
* Removed defaultCompilerNixName.
* cabalProject, cabalProject', hackage-project and hackage-package
  now require a `compiler-nix-name` argument.
* `haskell-nix.tool` and `.tools` now require a `compiler-nix-name` argument.
  New functions `p.tool` and `p.tools` (where p is a project) do not.
  Like `shellFor { tools = ... }` they will use the compiler nix name
  from the project (including stack projects where it is derived from
  the resolver).
* `haskell-nix.alex` and `haskell-nix.happy` have been removed. Use
  `p.tool "alex" "3.2.5"` or `shellFor { tools = { alex = "3.2.5"; } }`.
* `haskell-nix.nix-tools` -> `haskell-nix.nix-tools.ghc883` (it includes
  the hpack exe now).
* `haskell-nix.cabal-install` ->
  `p.tool "cabal" "3.2.0.0"` or `shellFor { tools = { cabal = "3.2.0.0"; } }`
* `haskell-nix.haskellNixRoots` -> `haskell-nix.roots ghc883` or `p.roots`

## June 25, 2020
* Haddock docs are now built in their own derivation when needed (not as part
  of the component build).
  They should build automatically when something (such as `shellFor`) attempts
  to accesses the `.doc` attribute of component.

## December 27, 2019
* Fix overlays/bootstrap.nix to provide LLVM 6, not LLVM 5, to ghc-8.6.X compilers.

## November 18, 2019
  * Changed the `cleanSourceHaskell` to accept an attrset of `src` and
    (optional) `name` parameters. This allows you to keep the source
    derivation name constant, so that your builds are always
    cached. Usage of `cleanSourceHaskell` will need to be updated.

## October 12, 2019
 * [`shellFor`](https://ican-group.github.io/haskell.nix/reference/library.html#shellfor) no longer sets `CABAL_CONFIG` by default.
   This avoids surprising users, but means that Cabal may select a plan which is different to your Haskell.nix package set.
   If you would like the old behaviour, use `shellFor { exactDeps = true; }`.

## August 9, 2019
 * Add the [`haskellLib.collectComponents`](https://ican-group.github.io/haskell.nix/reference/library.html#haskelllib) function.

## June 21, 2019
 * Add `ghcWithPackages` and `ghcWithHoogle` to hsPkgs ([documentation](https://ican-group.github.io/haskell.nix/reference/library.html#ghcwithpackages).
 * Benchmark components can now build successfully.
 * Reduced the closure bloat of nix-tools, and added closure size limit to CI.
 * Added more reference documentation and set up auto-generated
   documentation for [Module Options](https://ican-group.github.io/haskell.nix/reference/modules.html).
 * Miscellaneous bug fixes.

## June 7, 2019
  * Several additions to the [documentation](https://ican-group.github.io/haskell.nix/).
    * More information about getting nix-tools, Haskell.nix, pinning.
    * Updates the stack-to-nix and cabal-to-nix guides.
    * Adds a section on development environments.
    * Adds a little information about cross compilation.
    * Adds a (partially complete) reference section (command line manuals, library reference).
    * Symlinks the changelog into the documentation pages.

## May 29, 2019
  * Added `shellFor` function to package set.

## May 28, 2019
  * Added `snaphots` and `haskellPackages` attributes to the
    Haskell.nix top-level.

## May 22, 2019
  * Add the `cleanSourceHaskell` utility function to the Haskell.nix
    top-level.

## May 21, 2019
  * Add the `callCabalProjectToNix` function, which uses "import from
    derivation" (IFD) so that nix-tools doesn't need to be run
    manually.
  * The `hackage.nix` update process has changed, so that Cabal index
    state hashes are also included in the generated repo.

## May 20, 2019
  * Remove Travis CI in favour of Buildkite.

## May 17, 2019
  * Add the `callStackToNix` function, which uses "import from
    derivation" (IFD) so that `stack-to-nix` doesn't need to be run
    manually.

## Mar 15, 2019
  * `overlays` was renamed to `extras` in
    [#79](https://github.com/ican-group/haskell.nix/pull/79)
    to prevent confusion between the notion of Nix overlays.

    Therefore `plan-pkgs` and `stack-pkgs` as generated by `plan-to-nix` and `stack-to-nix` will
    expose `extras` instead of `overlay`. Similarly `mkStackPkgSet`, `mkPkgSet` and `mkCabalProjectPkgSet`
    take a `pkg-def-extras` instead of `pkg-def-overlay` argument.  If you are using `iohk-nix`, the
    `iohk-overlay` was parameter was renamed to `iohk-extras`.

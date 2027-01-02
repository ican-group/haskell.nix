# MicroHs (https://github.com/augustss/MicroHs), a small Haskell compiler that
# translates to combinators and runs them on a C runtime.
#
# Provides, under `haskell-nix`:
#
#   * `mkMicroHs { src, version, patches, ... }` -- builds and installs a
#     MicroHs (mhs, mcabal, cpphs, mhs-lsp and the `base` package).  `src` and
#     `patches` are arguments so a MicroHs fork or a patch series (the one the
#     MicroHs-booted ghc914-sh uses, say) can reuse this derivation.
#
#   * `microhs` -- MicroHs 0.18.8.0, which has augustss/MicroHs#609
#     (-XNoImplicitPrelude / -XImplicitPrelude on the command line), with a
#     patch that applies that flag to every module compiled from source.
#
#   * `microhsPackage { src, depends, ... }` -- builds and installs one Cabal
#     package with mcabal (MicroCabal).  `depends` are other `microhsPackage`s.
#
#   * `microhsHackagePackage { name, version, depends, ... }` -- the same for a
#     package from Hackage, fetched with the sha256 hackage.nix records.
#
#   * `microhsHackage.<name>` -- a few such Hackage packages; at the moment
#     `ghc-compat`, which mcabal makes every package depend on.  Every MicroHs
#     has its own as `passthru.ghc-compat`, since packages built by different
#     MicroHs versions do not mix.
#
# All of it is native only: under a cross nixpkgs these throw, pointing at
# `buildPackages.haskell-nix.*` (see `nativeOnly`).
#
# No GHC is involved anywhere.  MicroHs ships its compiler as generated C
# (`generated/mhs.c`), which a C compiler turns into a working `mhs`; that
# `mhs` then recompiles the compiler from its Haskell sources (with our
# patches applied) twice, and upstream's `make bootstrap` checks the two
# results are identical.  So patches to the Haskell sources take effect without
# anyone having to regenerate and commit `generated/mhs.c`.
final: prev:
let
  inherit (final) lib;

  # MicroHs is built and used natively only.  Its build runs the mhs it has
  # just compiled, and the installed mhs links programs with a runtime
  # (eval.o, MachDeps.h) compiled for the platform it runs on, so neither
  # works with a cross stdenv.  Say so instead of failing in the build.
  nativeOnly = what: stdenv: x:
    if stdenv.hostPlatform != stdenv.buildPlatform
      then throw ("haskell-nix.${what}: MicroHs cannot be built or used for a cross host"
        + " (build ${stdenv.buildPlatform.config}, host ${stdenv.hostPlatform.config});"
        + " use pkgs.buildPackages.haskell-nix.${what} for one that runs on the build platform.")
      else x;

  mkMicroHs = lib.makeOverridable (
    { src
    , version
    , patches ? []
      # The MicroCabal sources mcabal is compiled from.  MicroHs records it
      # only as an unpinned submodule, so it is passed separately.  When null,
      # the shipped generated/mcabal.c is used.
    , microcabalSrc ? null
    , pname ? "microhs"
    , stdenv ? final.stdenv
      # Run the checks that come with the source (see `checkPhase`).
    , doCheck ? true
    }:
    nativeOnly "microhs" stdenv (stdenv.mkDerivation (finalAttrs: {
      inherit pname version src patches doCheck;

      # `mhs.conf` names the C compiler mhs uses to turn the C it generates
      # into executables.  Point it at this stdenv's compiler so the installed
      # mhs works without a `cc` on the PATH.
      postPatch = ''
        substituteInPlace mhs.conf.in \
          --replace-fail 'cc = "cc"' 'cc = "${stdenv.cc}/bin/${stdenv.cc.targetPrefix}cc"'
      '';

      # mhs and mcabal keep caches and installed packages under $HOME.
      #
      #  1. `bin/mhs` from the shipped generated/mhs.c (stage 0).
      #  2. `make bootstrap`: stage 0 compiles the (patched) compiler sources
      #     to stage 1, stage 1 compiles them again to stage 2, the two C files
      #     must be equal, and stage 2 becomes bin/mhs and generated/mhs.c.
      #  3. Every other program and the `base` package are rebuilt with that
      #     compiler rather than taken from generated/, so they contain our
      #     patches (mhs-lsp has the whole compiler in it) and match the
      #     combinator and package formats of the runtime they are linked with
      #     (a patch series may change those).  Since 0.18.8 `base` uses CPP,
      #     and mhs runs the cpphs in ../libexec next to it, so the shipped
      #     cpphs is built first; cpphs itself is regenerated from the
      #     cpphssrc submodule (see `bootstrapcpphs` in the Makefile, whose
      #     submodule-fetching dependency the .git file satisfies) when the
      #     source has it, and mcabal from `microcabalSrc` when that is given.
      #  4. `bin/install` (Tools/Install.hs) builds mhs, mcabal, mhs-lsp,
      #     tester and cpphs (in libexec) from generated/*.c and installs them
      #     with the runtime and base.  The install is relocatable: mhs finds
      #     ../mhs-$VERSION next to its own bin directory.
      buildPhase = ''
        runHook preBuild
        export HOME=$TMPDIR

        make bin/mhs
        make bootstrap

        rm generated/install.c generated/base.pkg
        make generated/install.c
        if grep -q '^libexec/cpphs:' Makefile; then make libexec/cpphs; fi
        make generated/base.pkg

        rm generated/mhs-lsp.c generated/tester.c
        make generated/mhs-lsp.c generated/tester.c
        if [ -n "$(ls -A cpphssrc/malcolm-wallace-universe 2>/dev/null)" ]; then
          touch cpphssrc/malcolm-wallace-universe/.git
          make bootstrapcpphs
        fi
      '' + lib.optionalString (microcabalSrc != null) ''
        ln -s ${microcabalSrc} ../MicroCabal
        rm generated/mcabal.c
        make generated/mcabal.c
      '' + ''
        make bin/install

        runHook postBuild
      '';

      # The #609 test (tests/noimpprelude-cold.sh) compiles library
      # modules from source with a cold cache, so it exercises the patched
      # compiler on more than itself.  Only sources carrying #609 have it.
      checkPhase = ''
        runHook preCheck
        bin/mhs -r Example
        if [ -f tests/noimpprelude-cold.sh ]; then
          (cd tests && sh noimpprelude-cold.sh ../bin/mhs)
        fi
        runHook postCheck
      '';

      installPhase = ''
        runHook preInstall
        bin/install -i$out GMPFLAGS= GMPLIBS=
        runHook postInstall
      '';

      doInstallCheck = true;
      installCheckPhase = ''
        runHook preInstallCheck
        [ "$($out/bin/mhs --numeric-version)" = "${version}" ] || {
          echo "mhs reports version $($out/bin/mhs --numeric-version), expected ${version}" >&2
          exit 1
        }
        mkdir $TMPDIR/installcheck
        cd $TMPDIR/installcheck
        printf 'main :: IO ()\nmain = putStrLn "Hello from MicroHs"\n' > Hello.hs
        PATH= $out/bin/mhs Hello.hs -ohello
        [ "$(./hello)" = "Hello from MicroHs" ]
        cd - > /dev/null
        runHook postInstallCheck
      '';

      passthru = {
        # Where `mcabal install` puts packages, relative to an install prefix
        # (this one, or a `microhsPackage`'s).
        pkgDbSubdir = "mhs-${version}";
        # ghc-compat built with this MicroHs: mcabal makes every package
        # depend on it, so it is `microhsPackage`'s default `depends`.
        ghc-compat = microhsHackagePackage {
          name = "ghc-compat";
          version = "0.5.11.0";
          microhs = finalAttrs.finalPackage;
          depends = [];
        };
      };

      meta = {
        description = "Small compiler for Haskell";
        homepage = "https://github.com/augustss/MicroHs";
        license = lib.licenses.asl20;
        mainProgram = "mhs";
        platforms = lib.platforms.unix;
      };
    })));

  # MicroHs v0.18.8.0 (2026-12-29), which has augustss/MicroHs#609.
  microhsSrc = final.fetchFromGitHub {
    owner = "augustss";
    repo = "MicroHs";
    rev = "v0.18.8.0";
    # For cpphssrc, the cpphs sources (see mkMicroHs's buildPhase).
    fetchSubmodules = true;
    hash = "sha256-fWiqEawpVp8XCRk13yqPqJeAw/khwm1jxOYQP8djo4c=";
  };

  # MicroCabal as of 2026-12-28, its last commit before v0.18.8.0 regenerated
  # generated/mcabal.c (upstream does not record which commit that was).
  # The patch makes the Paths_ module it generates import Prelude explicitly,
  # as Cabal's does, so it compiles under `mhs-options: -XNoImplicitPrelude`,
  # which the MicroHs patch below applies to every module of a package.
  microcabalSrc = final.applyPatches {
    name = "microcabal-src";
    src = final.fetchFromGitHub {
      owner = "augustss";
      repo = "MicroCabal";
      rev = "f8ab43e7f1c61c1718524983182c8430d0b30685";
      hash = "sha256-rCwzeekMYja/nAUmV5hXWNQ+GLJS7WIyPbp+8FlK56s=";
    };
    patches = [ ../patches/microhs/microcabal-paths-import-prelude.patch ];
  };

  microhs = mkMicroHs {
    src = microhsSrc;
    inherit microcabalSrc;
    version = "0.18.8.0";
    # Upstream applies -XNoImplicitPrelude only to a module compiled directly
    # as a top module.  mcabal names only a library's exposed-modules and an
    # executable's main-is, so a package with `mhs-options:
    # -XNoImplicitPrelude` kept the implicit Prelude in its other modules.
    # The patch applies the flag to every module compiled from source, as
    # GHC does, except mhs's own library.  Upstream also does not record the
    # mode in a saved (-C) cache, so an entry compiled in one mode is reused
    # in the other; the patch fixes that too, and extends
    # tests/noimpprelude-cold.sh to check both.  See the patch's header.
    patches = [ ../patches/microhs/no-implicit-prelude-source-modules.patch ];
  };

  # All the `microhsPackage`s a package needs, itself included, first come
  # first kept.
  closure = pkgs: lib.unique (lib.concatMap (p: p.passthru.mhsPackageClosure) pkgs);

  microhsPackage = lib.makeOverridable (
    { src
    , pname ? null
    , version ? null
    , name ? if pname != null && version != null then "${pname}-${version}" else "microhs-package"
    , microhs ? final.haskell-nix.microhs
      # `microhsPackage`s this one needs, built with the same `microhs`.
      # mcabal makes every package except base and ghc-compat itself depend
      # on ghc-compat, so that is the default.
    , depends ? [ microhs.ghc-compat ]
      # Cabal flags, e.g. [ "-foo" "bar" ].
    , flags ? []
      # Extra mhs options for every module (mcabal --options=).
    , mhsOptions ? []
    , stdenv ? final.stdenv
    }:
    let
      deps = closure depends;
      pkgPath = lib.concatMapStringsSep ":" (d: "${d}/${microhs.pkgDbSubdir}") deps;
      # A package built by another MicroHs has another package format and
      # directory (mhs-$VERSION), so mixing them cannot work.
      mismatched = lib.filter (d: d.passthru.microhs.outPath != microhs.outPath) deps;
    in nativeOnly "microhsPackage" stdenv (
      if mismatched != []
      then throw ("haskell-nix.microhsPackage ${name}: dependencies built with another MicroHs"
        + " than ${microhs.name}: "
        + lib.concatMapStringsSep ", " (d: "${d.name} (${d.passthru.microhs.name})") mismatched
        + ".  Pass them the same `microhs`.")
      else stdenv.mkDerivation (finalAttrs: {
      inherit name src;
      nativeBuildInputs = [ microhs ];

      # `mcabal install` builds the library, executables and foreign
      # libraries of the package in the current directory and installs them
      # under $CABALDIR: libraries in mhs-$VERSION, executables in bin.  -a
      # adds the dependencies' package directories to mhs's package path
      # (after its own base).  mcabal does not fetch anything unless asked to
      # (-r, or a package name argument), so the sandbox's lack of network is
      # no problem.
      buildPhase = ''
        runHook preBuild
        export HOME=$TMPDIR
        export CABALDIR=$out
        mcabal ${lib.optionalString (deps != []) "-a${pkgPath}"} \
          ${lib.optionalString (flags != []) (lib.escapeShellArg "-f${lib.concatStringsSep " " flags}")} \
          ${lib.concatMapStringsSep " " (o: lib.escapeShellArg "--options=${o}") mhsOptions} \
          install
        runHook postBuild
      '';
      dontInstall = true;

      passthru = {
        inherit microhs;
        mhsPackageClosure = [ finalAttrs.finalPackage ] ++ deps;
        # The package directories for `mhs -a` (colon separated), this
        # package's included, e.g. to compile a program against it.
        mhsPackagePath = lib.concatMapStringsSep ":" (d: "${d}/${microhs.pkgDbSubdir}")
          ([ finalAttrs.finalPackage ] ++ deps);
      };
    })));

  microhsHackagePackage = { name, version, ... }@args:
    microhsPackage (builtins.removeAttrs args [ "name" "version" ] // {
      pname = name;
      inherit version;
      src = final.haskell-nix.hackageTarball { inherit name version; evalPackages = final.buildPackages; };
    });

  # `compiler-nix-name = "mhs"`: MicroHs as the compiler of a `cabalProject'`,
  # planned by make-install-plan with the stable-haskell cabal fork (which
  # has MicroHs support, haskell/cabal#11392) and built by the builders with
  # `Setup --mhs`.  mhs runs on the build platform and compiles for it, so
  # the same compiler serves every eval system.
  mhsCompiler = microhs.overrideAttrs (old: {
    passthru = old.passthru // {
      isMhs = true;
      isHaskellNixCompiler = true;
      targetPrefix = "";
      evalWith = lib.mapAttrs (_: _: mhsCompiler) final.haskell-nix.evalPackages;
    };
  });

in {
  haskell-nix = prev.haskell-nix // {
    compiler = prev.haskell-nix.compiler // { mhs = mhsCompiler; };
    inherit mkMicroHs microhs microhsPackage microhsHackagePackage;
    microhsHackage = {
      inherit (final.haskell-nix.microhs) ghc-compat;
    };
  };
  # The packages that come with mhs are in its own package database, not
  # built from ghc's boot package sources.
  ghc-boot-packages = prev.ghc-boot-packages // { mhs = {}; };
}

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
#   * `microhs` -- upstream MicroHs master plus augustss/MicroHs#609
#     (-XNoImplicitPrelude / -XImplicitPrelude / -XNoCPP on the command line).
#
#   * `microhsPackage { src, depends, ... }` -- builds and installs one Cabal
#     package with mcabal (MicroCabal).  `depends` are other `microhsPackage`s.
#
#   * `microhsHackagePackage { name, version, depends, ... }` -- the same for a
#     package from Hackage, fetched with the sha256 hackage.nix records.
#
#   * `microhsHackage.<name>` -- a few such Hackage packages; at the moment
#     `ghc-compat`, which mcabal makes every package depend on.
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

  mkMicroHs = lib.makeOverridable (
    { src
    , version
    , patches ? []
    , pname ? "microhs"
    , stdenv ? final.stdenv
      # Run the checks that come with the source (see `checkPhase`).
    , doCheck ? true
    }:
    stdenv.mkDerivation (finalAttrs: {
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
      #  3. The installer and the `base` package are rebuilt with that compiler
      #     rather than taken from generated/, so they match its combinator and
      #     package formats (a patch series may change them).
      #  4. `bin/install` (Tools/Install.hs) builds mhs, mcabal, mhs-lsp,
      #     tester and cpphs from generated/*.c and installs them with the
      #     runtime and base.  The install is relocatable: mhs finds
      #     ../mhs-$VERSION next to its own bin directory.
      buildPhase = ''
        runHook preBuild
        export HOME=$TMPDIR

        make bin/mhs
        make bootstrap

        rm generated/install.c generated/base.pkg
        make generated/install.c
        make generated/base.pkg
        make bin/install

        runHook postBuild
      '';

      # The PR #609 test (tests/noimpprelude-cold.sh) compiles library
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
      };

      meta = {
        description = "Small compiler for Haskell";
        homepage = "https://github.com/augustss/MicroHs";
        license = lib.licenses.asl20;
        mainProgram = "mhs";
        platforms = lib.platforms.unix;
      };
    }));

  # Upstream MicroHs master as of 2026-12-20 ("Fix typos").
  microhsSrc = final.fetchFromGitHub {
    owner = "augustss";
    repo = "MicroHs";
    rev = "520515c60cba8a791c1c94af9b43e3da17940bfb";
    hash = "sha256-1LnuwgYzW/AnHM6VFGMU7tdbWIxnEU/ds0Hp6d/iDxY=";
  };

  microhs = mkMicroHs {
    src = microhsSrc;
    version = "0.18.3.0";
    # augustss/MicroHs#609, without its regenerated generated/mhs.c (the
    # build regenerates it, see `mkMicroHs`).  Based on the commit above.
    patches = [ ../patches/microhs/pr609-no-implicit-prelude.patch ];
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
      # `microhsPackage`s this one needs.  mcabal makes every package except
      # base and ghc-compat itself depend on ghc-compat, so that is the default.
    , depends ? [ final.haskell-nix.microhsHackage.ghc-compat ]
      # Cabal flags, e.g. [ "-foo" "bar" ].
    , flags ? []
      # Extra mhs options for every module (mcabal --options=).
    , mhsOptions ? []
    , stdenv ? final.stdenv
    }:
    let
      deps = closure depends;
      pkgPath = lib.concatMapStringsSep ":" (d: "${d}/${microhs.pkgDbSubdir}") deps;
    in stdenv.mkDerivation (finalAttrs: {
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
    }));

  microhsHackagePackage = { name, version, ... }@args:
    microhsPackage (builtins.removeAttrs args [ "name" "version" ] // {
      pname = name;
      inherit version;
      src = final.haskell-nix.hackageTarball { inherit name version; evalPackages = final.buildPackages; };
    });

in {
  haskell-nix = prev.haskell-nix // {
    inherit mkMicroHs microhs microhsPackage microhsHackagePackage;
    microhsHackage = {
      ghc-compat = microhsHackagePackage {
        name = "ghc-compat";
        version = "0.5.11.0";
        depends = [];
      };
    };
  };
}

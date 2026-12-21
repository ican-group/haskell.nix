# overlays/stable-haskell-mhs.nix
#
# A GHC 9.14 (stable-haskell) Stage 1 compiler built by MicroHs, with no GHC,
# happy or alex anywhere in its build closure: the Nix form of phases 1-3 and
# 6 of stable-haskell/ghc#207 (`bootstrap/mhs/`, workflow
# `.github/workflows/mhs-stage2-demo-platform.yml`).
#
#   microhsGhcBoot      MicroHs 0.18.3.0 + the #207 patch series (which
#                       starts with the -XNoImplicitPrelude change of
#                       augustss/MicroHs#609), self-compiled, with the #207
#                       package overlay (base, deepseq, ghc-compat) and the
#                       Hackage packages Stage 1 needs installed into its
#                       mcabal registry.
#   ghc914-sh-mhs-stage1
#                       Stage 1 `ghc` (a MicroHs combinator program) plus the
#                       eight Stage 1 tools (unlit, happy, alex, genapply,
#                       deriveConstants, genprimopcode, ghc-pkg, hsc2hs), all
#                       built with mhs/cc.
#
# Exposed as `haskell-nix.mhs-boot.*`.  Native only, x86_64-linux and
# aarch64-darwin (the platforms #207 supports).
final: prev:
let
  pkgs = final;
  inherit (final) lib stdenv;

  mhsVersion = "0.18.3.0";

  # ── Pins ────────────────────────────────────────────────────────────────
  # stable-haskell/ghc#207 head (branch feat/stage1-mhs), the source of the
  # MicroHs patches, the package overlay, the Stage 1 build script and the
  # `__MHS__` compiler changes.  It is stable-ghc-9.14 plus #207; it merges
  # cleanly into stable-ghc-9.14-hn (the ghc914-sh pin).
  ghcMhsSrc = pkgs.fetchFromGitHub {
    owner = "stable-haskell"; repo = "ghc";
    rev = "f7ff8fb1167c494034d0a9c8dc51949e2d6cd7da";
    hash = "sha256-FHSEowVvyMQvmj1UjzG3CVf/btMW8/nuYAEGSG8ki2U=";
  };
  # The pins below are the defaults of the #207 workflow and of
  # bootstrap/mhs/build-stage1-mhs.sh at that commit.
  microhsSrc = pkgs.fetchFromGitHub {
    owner = "augustss"; repo = "MicroHs";
    rev = "87e6187127c80ea9e18f5e5812187d9a54f2a2ba";
    hash = "sha256-Q1Uy+I8bUFmZp3C1VuWLtVFuICoBmG4Nw6/OJgb1vIQ=";
  };
  happySrc = pkgs.fetchFromGitHub {
    owner = "stable-haskell"; repo = "happy";
    rev = "6d2b06467694aeebc7b36e8f4960b6b688748dd2";
    hash = "sha256-tsMoGpQvXuhLUAZctk69GXl/BjZ9/EUgiZR4FbV90x8=";
  };
  alexSrc = pkgs.fetchFromGitHub {
    owner = "stable-haskell"; repo = "alex";
    rev = "d8b3768f64fe293fea3472c9bc5cccd462f53ac1";
    hash = "sha256-rjiphk54x5N4UxYCZgVCm8hS6f8PwYh/rSqFWNQXOig=";
  };
  hsc2hsSrc = pkgs.fetchFromGitHub {
    owner = "stable-haskell"; repo = "hsc2hs";
    rev = "d7337d4343039ff315c52389b42d341b45848bf8";
    hash = "sha256-o+Uiyd7VX1d6U7cU8iJnBlYO5z5mSpkq5mOMTehXvR0=";
  };
  # ghc-pkg is built against Cabal + Cabal-syntax + mhs-compat-shims from the
  # stable-haskell/cabal MicroHs branch (stable-haskell/cabal#533).  The script
  # clones the branch tip; this is the tip as of 2026-12-21 (also the
  # `cabal_mhs_ref` the #207 workflow builds cabal-install from).
  cabalMhsSrc = pkgs.fetchFromGitHub {
    owner = "stable-haskell"; repo = "cabal";
    rev = "30753267b8e11f036855756220b559d4a2c3aea3";
    hash = "sha256-BQ+JG7rp+BFpXTUKJthyqbzBvUd3ayoXpFA7biisHV0=";
  };

  # ── mcabal's downloads, pinned ──────────────────────────────────────────
  # mcabal resolves versions from a Stackage snapshot and fetches with
  # `curl -s -o FILE URL`.  The build has no network, so a `curl` that serves
  # these pinned files stands in for it; any other URL fails the build, so a
  # new download shows up as an error naming its URL.  The versions are what
  # mcabal picked on 2026-12-21 (Stackage nightly-2026-12-21 plus mcabal's own
  # distribution package list).
  stackageNightly = "nightly-2026-12-21";
  stackageSnapshot = pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/commercialhaskell/stackage-snapshots/master/nightly/2026/12/21.yaml";
    sha256 = "d1e9c904a0c4b87c8add825d661a91ab79139a194e0bdb4d1b57780e6a80e3f9";
  };
  hackageTarballs = {
    "array-mhs-0.5.8.1"             = "sha256-PQ8VvuHiXheEcOuHYkMiDUT4PlEVS8YB9Z2gy3At6DE=";
    "async-2.2.6"                   = "sha256-FIVxvBiAAxASQdpsSRMdBzJOY6iO0oOoTe8ulpRZlhk=";
    "containers-0.8.1"              = "sha256-m9D1FWMGsEp5nDL/SaYSn3yN1uyWxt3reIWXX//8npk=";
    "exceptions-0.10.11"            = "sha256-UaUvFv313OZSdV33OvNQSgPf2tvxpC8NvERLP/z3b+w=";
    "filepath-1.5.5.0"              = "sha256-h+b1D0P/zik/1DEYTTIf8RpIDSg2nd4waqrkULpKfR4=";
    "ghc-compat-0.5.11.0"           = "sha256-UuckPuWZE/+vxWP0TTM6Bftm6yFubIjIlSF6LsvM/V0=";
    "mtl-2.3.2"                     = "sha256-P5qpT6zTknoqDxiWi/wyALakirURLtDH7DTFN4X9ZLY=";
    "os-string-2.0.10"              = "sha256-9oK4phIaCfyCDOadmeM7+psalZUFZj7y/t6+e5XHWqU=";
    "parsec-3.1.18.0"               = "sha256-QC+fEzpxRiZ4+cJXk09QT1XkQdcMVKc+5wWCGCRQ0K8=";
    "pretty-1.1.3.6"                = "sha256-6xLMI8uvfT8+Kl6ATi4N2yotmNOtRWYX0bh/05UdZug=";
    "random-mhs-1.3.2.2"            = "sha256-a/Y4CUIm63Yx0Fe2P7yhDIs9NUsgjOUjtG9BXyPGipc=";
    "splitmix-0.1.3.2"              = "sha256-ph1OizD1oWUm19MRcbZ0rnkk0iB/N4Bg0TNjvYeU3ow=";
    "time-1.15"                     = "sha256-T6ITj1ya+WUovtsOW6ZZ/moPMDMaOlPOIk9fYslzYhg=";
    "transformers-0.6.2.0"          = "sha256-Zb4jQrfOPaCvwoXBc9m+SRHTta8aJ44J8JNok632KGM=";
    "unordered-containers-0.2.21.1" = "sha256-6KwjAgrBTH+H6PbxBP45acItTBjkH19icMhQucA6J5o=";
  };
  # mcabal only reads the `nightly` entry of snapshots.json.
  snapshotsJson = pkgs.writeText "snapshots.json"
    (builtins.toJSON { nightly = stackageNightly; });
  urlMap =
    [ { url = "https://stackage-haddock.haskell.org/snapshots.json"; file = snapshotsJson; }
      { url = "https://raw.githubusercontent.com/commercialhaskell/stackage-snapshots/master/nightly/2026/12/21.yaml"; file = stackageSnapshot; }
    ] ++ lib.mapAttrsToList (p: hash: rec {
      url = "https://hackage.haskell.org/package/${p}/${p}.tar.gz";
      file = pkgs.fetchurl { inherit url hash; };
    }) hackageTarballs;
  offlineCurl = pkgs.writeShellScriptBin "curl" ''
    # Offline stand-in for mcabal's `curl -s -o FILE URL`.
    out= url=
    while [ $# -gt 0 ]; do
      case "$1" in
        -s) ;;
        -o) out=$2; shift ;;
        -o*) out=''${1#-o} ;;
        *) url=$1 ;;
      esac
      shift
    done
    case "$url" in
    ${lib.concatMapStrings (e: ''
      ${lib.escapeShellArg e.url}) cp ${e.file} "$out"; chmod u+w "$out"; exit 0 ;;
    '') urlMap}
    esac
    echo "offline curl: no pinned file for $url (add it to overlays/stable-haskell-mhs.nix)" >&2
    exit 1
  '';

  mkMicroHs = import ../compiler/microhs/mk-microhs.nix { inherit lib stdenv; };

  # Shell lines that lift the C stack limit for MicroHs-built programs, which
  # recurse on the C stack: to unlimited, else to the hard limit (finite on
  # macOS, 65532 KB, or under a systemd LimitSTACK).  Warns on stderr when
  # the result is below what #207 runs Stage 2 with (`ulimit -s 65536`; on
  # macOS the link-time -stack_size sizes the main thread instead, so its
  # 65532 KB maximum is accepted).
  liftStack = ''
    ulimit -s unlimited 2>/dev/null || ulimit -s "$(ulimit -Hs)" 2>/dev/null || true
    case "$(ulimit -s)" in
      unlimited) ;;
      *) [ "$(ulimit -s)" -ge 65532 ] ||
           echo "warning: C stack limit is $(ulimit -s) KB (hard limit $(ulimit -Hs) KB); MicroHs-built programs may segfault" >&2 ;;
    esac
  '';

  # The stage-0 (C bootstrap) mhs cannot compile the patched GHC/Generics.hs,
  # so the self-compile puts upstream's copy first on its search path.
  stage0Shim = pkgs.runCommand "microhs-stage0-shim" { } ''
    mkdir -p $out/GHC
    cp ${microhsSrc}/lib/GHC/Generics.hs $out/GHC/Generics.hs
  '';

  # ── Phase 2: MicroHs + #207 patches + package registry ──────────────────
  microhsGhcBoot = (mkMicroHs {
    pname = "microhs-ghc-boot";
    version = mhsVersion;
    src = microhsSrc;
    selfCompile = true;
    inherit stage0Shim;
  }).overrideAttrs (old: {
    nativeBuildInputs = (old.nativeBuildInputs or []) ++ [ pkgs.git offlineCurl pkgs.perl ];
    # The #207 series, in order (`git am` in the workflow; plain applies here).
    postPatch = ''
      for p in ${ghcMhsSrc}/bootstrap/mhs/patches/microhs/*.patch; do
        echo "applying $(basename $p)"
        git apply "$p"
      done
    '';
    # Phase 2d: rebuild base/deepseq/ghc-compat from the #207 overlay, then
    # install the Hackage packages Stage 1 imports (with #207's os-string and
    # pretty patches), mirroring the workflow step.
    postInstall = ''
      export PATH=$out/bin:$out/libexec:$PATH
      export CABALDIR=$out
      # A copy of #207's bootstrap/mhs whose scripts run without /usr/bin/env
      # (at the same depth, as check-shim-visibility.sh finds the tree root
      # from its own path).
      mkdir -p $TMPDIR/ghc-root/bootstrap
      cp -R --no-preserve=mode ${ghcMhsSrc}/bootstrap/mhs $TMPDIR/ghc-root/bootstrap/mhs
      for f in $TMPDIR/ghc-root/bootstrap/mhs/*.sh; do
        sed -i -e 's|#!/usr/bin/env bash|#!${pkgs.runtimeShell}|' \
               -e 's|#!/usr/bin/env sh|#!${pkgs.runtimeShell}|' "$f"
        chmod +x "$f"
      done
      mcabal update
      mcabal fetch ghc-compat
      MHS_BIN=$out/bin/mhs MCABAL_BIN=$out/bin/mcabal MHS_SRC=$PWD \
        PKG_OUT_DIR=$TMPDIR/stage1-overlay/packages \
        bash $TMPDIR/ghc-root/bootstrap/mhs/rebuild-mhs-packages.sh
      cp -R $TMPDIR/stage1-overlay/. $out/mhs-${mhsVersion}/
      chmod -R u+w $out/mhs-${mhsVersion}
      mkdir -p $TMPDIR/mcabal-work
      (
        cd $TMPDIR/mcabal-work
        mcabal fetch os-string
        patch -d $out/packages/os-string-2.0.10 -p1 \
          < ${ghcMhsSrc}/bootstrap/mhs/patches/os-string/0001-import-prelude-under-mhs.patch
        mcabal -r install os-string
        mcabal fetch pretty
        patch -d $out/packages/pretty-1.1.3.6 -p1 \
          < ${ghcMhsSrc}/bootstrap/mhs/patches/pretty/0001-build-with-microhs.patch
        (cd $out/packages/pretty-1.1.3.6 && mcabal install)
        for pkg in containers parsec time async random; do
          mcabal -r install $pkg
        done
        mcabal fetch filepath
        cd $out/packages/filepath-1.5.5.0
        mhs -a -a$out/mhs-${mhsVersion} -Pfilepath-1.5.5.0 -i -i. -XCPP \
          System.FilePath.Posix System.FilePath.Windows \
          System.OsPath System.OsPath.Encoding System.OsPath.Internal \
          System.OsPath.Posix System.OsPath.Posix.Internal System.OsPath.Types \
          System.OsPath.Windows System.OsPath.Windows.Internal \
          -o filepath-1.5.5.0.pkg
        mhs -Q filepath-1.5.5.0.pkg $out/mhs-${mhsVersion}
      )
      printf 'base-%s.pkg' ${mhsVersion} > $out/mhs-${mhsVersion}/System/FilePath.txt
      touch $out/mhs-${mhsVersion}/.filepath-no-dup-v1
      touch $out/mhs-${mhsVersion}/packages/.cabal-mhs-toolchain-v3.stamp
      # The Stage 1 build wires its toolchain from the patched runtime source.
      mkdir -p $out/share/microhs
      cp -R src/runtime $out/share/microhs/runtime
    '';
  });

  # ── Phases 3 + 6: Stage 1 tools and Stage 1 ghc ─────────────────────────
  # One derivation, as the stages pass `.mhscache` checkpoints between them
  # (~20 min on x86_64-linux).
  stage1Stages = [ "gen-primops" "ghc-boot" "stage-01b" "stage-02a-prelude"
                   "stage-02" "stage-03" "stage-04" "stage-05" "stage-06"
                   "stage-07" "stage-08" "ghc" "test" ];

  ghcMhsStage1Build = stdenv.mkDerivation {
    pname = "ghc914-sh-mhs-stage1";
    version = "9.14";
    src = ghcMhsSrc;
    nativeBuildInputs = with pkgs; [
      git perl python3 autoconf automake gnum4 which file
      stdenv.cc.bintools.bintools
    ];
    # openssl: ghc-pkg (via cabal's mhs-compat-shims) links -lcrypto.
    buildInputs = [ pkgs.gmp pkgs.zlib pkgs.libffi pkgs.ncurses pkgs.openssl ];
    dontConfigure = true;

    # The scripts and the tool wrappers they write start with
    # `#!/usr/bin/env sh|bash`, which the build sandbox does not have.
    #
    # The Stage 1 must also identify itself as haskell.nix's does, as cabal
    # hashes the compiler's version and `Project Unit Id` into every unit
    # Stage 2 builds, and the Stage 2 plan is made with the stage1 dummy
    # (lib/dummy-ghc.nix): version `9.14` (the munged form, see ghcVersion in
    # overlays/stable-haskell.nix) rather than `9.14.0`, and unit id
    # `ghc-9.14-inplace` (stage1Project's `--ipid`) rather than `ghc`.
    postPatch = ''
      grep -q '^version = Version \[9,14,0\] \[\]$' bootstrap/mhs/build-stage1-mhs.sh
      grep -q '^cProjectUnitId = "ghc"$' bootstrap/mhs/build-stage1-mhs.sh
      sed -i -e 's/^version = Version \[9,14,0\] \[\]$/version = Version [9,14] []/' \
             -e 's/^cProjectUnitId = "ghc"$/cProjectUnitId = "ghc-9.14-inplace"/' \
        bootstrap/mhs/build-stage1-mhs.sh
      # The generated Paths modules of happy, alex and hsc2hs return the
      # build tree's share/bin dirs; make them return the installed ones
      # (MHS_FINAL_SHARE/MHS_FINAL_BIN are set to $out/... in buildPhase).
      sed -i -e 's|return "\$SHARE_DIR|return "$MHS_FINAL_SHARE|' \
             -e 's|return ("\$SHARE_DIR|return ("$MHS_FINAL_SHARE|' \
             -e 's|getBinDir = return "\$BIN_DIR"|getBinDir = return "$MHS_FINAL_BIN"|' \
        bootstrap/mhs/build-stage1-mhs.sh
      for f in bootstrap/mhs/*.sh; do
        sed -i -e 's|#!/usr/bin/env bash|#!${pkgs.runtimeShell}|' \
               -e 's|#!/usr/bin/env sh|#!${pkgs.runtimeShell}|' "$f"
      done
    '';

    buildPhase = ''
      runHook preBuild
      export HOME=$TMPDIR/home
      mkdir -p $HOME
      export MHS_FINAL_SHARE=$out/share MHS_FINAL_BIN=$out/bin
      ROOT=$PWD
      # The tools already read $out/share while the build runs (happy's
      # templates generate alex's parser): point it at the build tree until
      # installPhase copies the real thing.
      mkdir -p $out $ROOT/_build/mhs-stage1/share
      ln -s $ROOT/_build/mhs-stage1/share $out/share
      MHS=${microhsGhcBoot}
      V=${mhsVersion}

      # $HOME/.mcabal: a writable copy of the registry (the scripts expect it
      # there and may install into it).
      cp -R --no-preserve=mode $MHS $HOME/.mcabal
      chmod +x $HOME/.mcabal/bin/* $HOME/.mcabal/libexec/*
      OUT=$HOME/.mcabal

      # Toolchain wiring, as at the end of workflow phase 2.
      TC=$ROOT/_build/mhs-stage1/toolchain
      mkdir -p $TC/bin $TC/mhs-$V/src
      cp -p $OUT/bin/mhs $TC/bin/mhs
      ln -sfn $OUT/libexec/cpphs $TC/bin/cpphs
      for entry in $OUT/mhs-$V/*; do
        [ "$(basename $entry)" = src ] && continue
        ln -sfn $entry $TC/mhs-$V/$(basename $entry)
      done
      cp -R $OUT/share/microhs/runtime $TC/mhs-$V/src/runtime
      rm -f $TC/mhs-$V/packages
      mkdir -p $TC/mhs-$V/packages
      for entry in $OUT/mhs-$V/packages/*; do
        [ "$(basename $entry)" = MicroHs-$V ] && continue
        ln -sfn $entry $TC/mhs-$V/packages/$(basename $entry)
      done
      mkdir -p $TC/mhs-$V/packages/MicroHs-$V/data/src
      ln -sfn $OUT/mhs-$V/packages/MicroHs-$V/data/mhs.conf \
        $TC/mhs-$V/packages/MicroHs-$V/data/mhs.conf
      cp -R $OUT/share/microhs/runtime $TC/mhs-$V/packages/MicroHs-$V/data/src/runtime
      $TC/bin/mhs --version

      # The script checks out a pinned commit in each tool source; give it
      # local repositories (and an unreachable origin, whose fetch it ignores).
      mkrepo() {
        cp -R --no-preserve=mode "$2" "$1"
        git -C "$1" init -q
        git -C "$1" add -A
        GIT_AUTHOR_DATE="1970-01-01T00:00:01+0000" GIT_COMMITTER_DATE="1970-01-01T00:00:01+0000" \
          git -C "$1" -c user.name=nix -c user.email=nix@localhost commit -qm src
        git -C "$1" remote add origin "file:///nonexistent"
      }
      mkrepo $TMPDIR/happy-src ${happySrc}
      mkrepo $TMPDIR/alex-src ${alexSrc}
      mkrepo $TMPDIR/hsc2hs-src ${hsc2hsSrc}
      export HAPPY_SRC=$TMPDIR/happy-src HAPPY_COMMIT=$(git -C $TMPDIR/happy-src rev-parse HEAD)
      export ALEX_SRC=$TMPDIR/alex-src ALEX_COMMIT=$(git -C $TMPDIR/alex-src rev-parse HEAD)
      export HSC2HS_SRC=$TMPDIR/hsc2hs-src HSC2HS_COMMIT=$(git -C $TMPDIR/hsc2hs-src rev-parse HEAD)
      cp -R --no-preserve=mode ${cabalMhsSrc} $TMPDIR/cabal-mhs-src
      export CABAL_MHS_SRC=$TMPDIR/cabal-mhs-src

      # mhs recurses on the C stack (see the script's own ulimit comment).
      ${liftStack}

      MHS_HEAP=700M bash bootstrap/mhs/build-stage1-mhs.sh tools
      for st in ${lib.concatStringsSep " " stage1Stages}; do
        echo "=== $(date -u +%T) build-stage1-mhs.sh $st ==="
        MHS_HEAP=700M bash bootstrap/mhs/build-stage1-mhs.sh $st
      done
      runHook postBuild
    '';

    # Relocatable layout as the workflow's "Install relocatable Stage 1 ghc
    # wrapper" step: bin/ghc passes -B<prefix>/lib and the mhs RTS flags.
    installPhase = let
      ghcRts = if stdenv.hostPlatform.isDarwin
               then "+RTS -j -H250M -K16M -g140M -RTS"
               else "+RTS -j -H250M -K48M -g140M -RTS";
    in ''
      runHook preInstall
      S1=_build/mhs-stage1
      rm $out/share
      mkdir -p $out $out/libexec
      cp -R $S1/bin $S1/lib $S1/share $out/
      mv $out/bin/ghc $out/bin/ghc.bin
      # libexec/ghc: the RTS flags only, for wrappers that pass their own -B
      # (the ghc914-sh stage1Compiler); bin/ghc: also -B<prefix>/lib.
      printf '#!%s\nexec %s %s "$@"\n' ${pkgs.runtimeShell} $out/bin/ghc.bin "${ghcRts}" \
        > $out/libexec/ghc
      printf '#!%s\nexec %s %s -B%s "$@"\n' ${pkgs.runtimeShell} $out/bin/ghc.bin "${ghcRts}" $out/lib \
        > $out/bin/ghc
      chmod +x $out/bin/ghc $out/libexec/ghc
      for f in $out/bin/*; do
        if head -c 2 "$f" | grep -q '#!'; then
          sed -i 's|#!/usr/bin/env sh|#!${pkgs.runtimeShell}|' "$f"
        fi
      done
      # (Their Paths modules already return $out/share; this keeps the
      # standard override variables working.)
      sed -i "2i export HAPPY_DATADIR=\''${HAPPY_DATADIR:-$out/share/happy}" $out/bin/happy
      sed -i "2i export ALEX_DATADIR=\''${ALEX_DATADIR:-$out/share/alex}" $out/bin/alex
      # Nothing may still point into the build tree.
      if grep -rl "$NIX_BUILD_TOP" $out; then
        echo "WARNING: the files above reference the build directory" >&2
      fi
      $out/bin/ghc --version
      $out/bin/ghc --info | sed -n 1,15p
      $out/bin/happy --version
      runHook postInstall
    '';

    dontStrip = true;
    passthru = { inherit microhsGhcBoot; };
    meta.platforms = [ "x86_64-linux" "aarch64-darwin" ];
  };

  # The installed Stage 1 with ghc wrappers that also lift the C stack limit:
  # mhs programs recurse on the C stack, and Linux gives the main thread
  # RLIMIT_STACK whatever the link-time stack size (the #207 workflow runs
  # Stage 2 under `ulimit -s 65536`).  Without it the Stage 1 ghc segfaults
  # on the first large module (GHC.Internal.Types).  They also end the
  # command line with `-j1`: with cabal's `-j4` this Stage 1 failed
  # ghc-internal twice, differently each time (an NCG "allocateRegsAndSpill:
  # Cannot read from uninitialized register" panic in GHC.Internal.Data.Bits,
  # then a bogus "Could not deduce k1 ~ *" in GHC.Internal.Data.Type.Coercion)
  # -- nondeterminism that points at `--make` concurrency (unique supplies,
  # say) in the MicroHs runtime's green threads; #207's Stage 2 uses -j1.  Kept out of the build
  # derivation so a wrapper change does not rebuild Stage 1.
  ghcMhsStage1 =
    let ghcRts = if stdenv.hostPlatform.isDarwin
                 then "+RTS -j -H250M -K16M -g140M -RTS"
                 else "+RTS -j -H250M -K48M -g140M -RTS";
        raw = ghcMhsStage1Build;
        ghcWrapper = name: extra: pkgs.writeShellScript name ''
          ${liftStack}
          exec ${raw}/bin/ghc.bin ${ghcRts} ${extra} "$@" -j1
        '';
    in pkgs.runCommand "ghc914-sh-mhs-stage1-${raw.version}" {
      passthru = { inherit microhsGhcBoot liftStack; build = raw; };
      meta.platforms = raw.meta.platforms;
    } ''
      mkdir -p $out/bin $out/libexec
      ln -s ${raw}/lib ${raw}/share $out/
      for f in ${raw}/bin/*; do
        case "$(basename $f)" in ghc) ;; *) ln -s $f $out/bin/ ;; esac
      done
      # libexec/ghc: no -B, for wrappers that pass their own (the ghc914-sh
      # stage1Compiler); bin/ghc: -B<prefix>/lib.
      ln -s ${ghcWrapper "ghc-mhs-libexec" ""} $out/libexec/ghc
      ln -s ${ghcWrapper "ghc-mhs" "-B${raw}/lib"} $out/bin/ghc
      $out/bin/ghc --numeric-version
    '';

in {
  haskell-nix = prev.haskell-nix // {
    mhs-boot = {
      inherit mkMicroHs microhsGhcBoot ghcMhsSrc;
      ghc914-sh-mhs-stage1 = ghcMhsStage1;
    };
  };
}

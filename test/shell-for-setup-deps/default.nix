{ stdenv, lib, cabal-install, cabalProject', runCommand, testSrc, compiler-nix-name, evalPackages, evalSystem, testCabalProjectLocal, testInputMap, buildPackages, pkgsBuildBuild }:

with lib;

let
  project = cabalProject' {
    inherit compiler-nix-name evalSystem;
    src = testSrc "shell-for-setup-deps";
    inputMap = testInputMap;
    cabalProjectLocal = testCabalProjectLocal;
  };

  env = project.shellFor {
    exposePackagesVia = "ghc-pkg";
    tools.hoogle = { inputMap = testInputMap; cabalProjectLocal = testCabalProjectLocal; };
    withHoogle = true;
  };

  # `run` uses the setup-depends as ordinary packages of a native shell.
  # (A cross shell's db holds host builds of them, which `runghc` cannot
  # run.  `cross-setup` below covers the cross case for a v2 shell.)
  nativeDisabled = stdenv.buildPlatform != stdenv.hostPlatform
    || compiler-nix-name == "ghc901" || compiler-nix-name == "ghc902" ||
    # TH breaks for ghc 9.4.3 cross compile for macOS with this test
    (stdenv.hostPlatform.isDarwin && __elem compiler-nix-name ["ghc941" "ghc942" "ghc943" "ghc944"]) ||
    # Segfaults in ghc-pkg on aarc64-linux for GHC 8.10
    (stdenv.hostPlatform.isLinux && stdenv.hostPlatform.isAarch64 && compiler-nix-name == "ghc8107");

  # `cross-setup` builds the package with a v2 cross shell's own `cabal`,
  # from the project's prepopulated index and without network access.  The
  # shell has to provide the custom `Setup.hs`'s `setup-depends` where that
  # cabal looks for them, or it rebuilds every one of them from source
  # (#1388).  Where they belong depends on the plan:
  #
  # * stable-haskell `-target` cross plans are two-stage: `Setup.hs` is
  #   compiled with the BUILD compiler, against build-stage units
  #   (`store/build/<platform>/`), and runs on the build machine.  Covered:
  #   ghcjs and musl64 (whose host and build platform dirs have the same
  #   name).  Not covered: mingwW64, whose shell fails the host-stage solve
  #   before getting this far (the store's `time` is "broken, missing
  #   dependency Win32", on master too).
  # * mainline compilers plan cross projects single-stage: `Setup.hs` is
  #   compiled with the cross compiler, against host units.  Only the
  #   JavaScript backend can run the result on the build machine (with
  #   node), and only from GHC 9.12, whose JS rts exports `HEAP8` (see
  #   overlays/bootstrap.nix).  The v1 shell is not covered: its plan solves
  #   the setup scope differently from the shell's cabal.
  compiler = buildPackages.haskell-nix.compiler.${compiler-nix-name};
  isStableHaskell = compiler.isStableHaskell or false;
  crossSetupDisabled =
    if isStableHaskell
      then !(stdenv.hostPlatform.isGhcjs
             || (stdenv.hostPlatform.isMusl && stdenv.hostPlatform.isx86_64
                 && !stdenv.buildPlatform.isMusl && stdenv.buildPlatform.isx86_64))
      else !stdenv.hostPlatform.isGhcjs
        || builtins.compareVersions compiler.version "9.12" < 0;

  projectV2 = project.appendModule {
    builderVersion = 2;
    shell.tools.cabal = {};
  };
  envV2 = projectV2.shellFor { withHoogle = false; };
  targetPrefix = stdenv.hostPlatform.config + "-";

in lib.recurseIntoAttrs ({
  meta.disabled = nativeDisabled && crossSetupDisabled;
  ifdInputs = lib.optionalAttrs (!nativeDisabled) {
    inherit (project) plan-nix;
  } // lib.optionalAttrs (!crossSetupDisabled) {
    plan-nix-v2 = projectV2.plan-nix;
  };
  run = stdenv.mkDerivation {
    name = "shell-for-setup-deps-test";

    buildCommand = ''
      ########################################################################
      # test shell-for with an example program

      cp ${./pkg/src}/*.hs .

      printf "checking that the shell env has the dependencies...\n" >& 2
      ${env.ghc}/bin/${env.ghc.targetPrefix}ghc-pkg list -v
      ${env.ghc}/bin/${env.ghc.targetPrefix}ghc-pkg check
      ${env.ghc}/bin/${env.ghc.targetPrefix}runghc conduit-test.hs

      touch $out
    '';

    meta = {
      platforms = platforms.all;
      disabled = nativeDisabled;
    };

    passthru = {
      # Used for debugging with nix repl
      inherit pkgSet;

      # Used for testing externally with nix-shell (../tests.sh).
      inherit project env;
    };
  };

  cross-setup = stdenv.mkDerivation {
    name = "shell-for-setup-deps-cross-setup-test";

    nativeBuildInputs = envV2.nativeBuildInputs
      ++ lib.optional (!isStableHaskell) pkgsBuildBuild.nodejs;
    buildInputs = envV2.buildInputs;

    buildCommand = ''
      set -o pipefail
      export HOME=$PWD/home
      export CABAL_DIR=$HOME/.cabal
      mkdir -p "$HOME/.cabal"
      # Dereference: the index cache may need regenerating for this cabal.
      cp -RL ${projectV2.dotCabalDir}/. "$HOME/.cabal/"
      chmod -R u+w "$HOME/.cabal"
      cp -r ${testSrc "shell-for-setup-deps"} ./src
      chmod -R +w src
      cd src
      # The shell hook as a user gets it on entering the shell: it seeds
      # the cabal store from the shell's composed store.
      source ${buildPackages.writeText "v2-shell-hook" envV2.shellHook}

    '' + (if isStableHaskell then ''
      cabal v2-build -v2 lib:pkg 2>&1 | tee build.log
    '' else ''
      # A JavaScript program starts with `#!/usr/bin/env node`.  Where there
      # is a /usr/bin/env (the darwin sandbox, or outside one) cabal runs the
      # custom `Setup` itself and this builds `pkg`.  The Linux sandbox has
      # none, so cabal compiles and links the `Setup` but cannot start it
      # (and relinks it on every run, so patching the line does not stick).
      # Then run the `Setup` command cabal logged with node instead, so its
      # `configure` (which lexes `pkg.cabal`) runs on every platform.
      ${targetPrefix}cabal v2-build -v2 lib:pkg 2>&1 | tee build.log || {
        grep -q "/setup/setup: createProcess: execvpe: does not exist" build.log
        setupCmd=$(sed -n "s|^Running: \(.*/pkg-0.1.0.0/setup/setup '--working-dir=.*\)|\1|p" build.log | head -1)
        if [ -z "$setupCmd" ]; then
          echo "FAIL: cabal did not log the Setup command it could not start" >&2
          exit 1
        fi
        eval "node $setupCmd"
      }
    '') + ''

      # Only `pkg` itself may be built: everything else, the setup's
      # dependencies included, comes from the shell's store.  (A plan line
      # may carry its machine: ` - build:hashable-1.5.1.0 (lib) ...`.)
      if grep -E "^ - ((build|host):)?[A-Za-z][A-Za-z0-9-]*-[0-9][0-9.]* \(" build.log \
         | grep -vE "^ - ((build|host):)?pkg-0.1.0.0 "; then
        echo "FAIL: cabal planned the packages above from source instead of reusing the shell's" >&2
        exit 1
      fi
    '' + (if isStableHaskell then ''
      # cabal compiled the `Setup` with the build compiler (the shell's
      # `with-build-compiler`), so it is a build machine executable and
      # runs here.
      # (Not `grep -q` in the pipeline: it stops at the first match, and
      # under pipefail the first grep's broken pipe then fails the test.)
      buildCompiler=$(sed -n 's/^with-build-compiler: //p' cabal.project.local)
      if [ -z "$buildCompiler" ] \
         || ! grep -F "Running: $buildCompiler " build.log | grep -- "--make .*pkg-0.1.0.0/setup" > /dev/null; then
        echo "FAIL: Setup.hs was not compiled with the build compiler ($buildCompiler)" >&2
        exit 1
      fi
      setup=$(find dist-newstyle -path "*/pkg-0.1.0.0/setup/setup" -type f | head -1)
      if [ -z "$setup" ]; then
        echo "FAIL: no Setup executable was built" >&2
        exit 1
      fi
      "$setup" --version
    '' else ''
      # cabal compiled the `Setup` with the cross compiler, for the host.
      grep -qE "^Running: [^ ]*/${targetPrefix}ghc .*--make .*setup" build.log || {
        echo "FAIL: cabal did not compile Setup.hs with the cross compiler" >&2
        exit 1
      }
      node dist-newstyle/build/*/*/pkg-*/setup/setup --version
    '') + ''

      touch $out
    '';

    meta = {
      platforms = platforms.all;
      disabled = crossSetupDisabled;
    };

    passthru = {
      inherit projectV2 envV2;
    };
  };
} // lib.optionalAttrs (!nativeDisabled) { inherit env; })

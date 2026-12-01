{ stdenv, lib, cabal-install, cabalProject', runCommand, testSrc, compiler-nix-name, evalPackages, evalSystem, testCabalProjectLocal, testInputMap, buildPackages }:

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
  # custom `Setup.hs` runs on the build machine, so the shell's cabal has to
  # compile it with the BUILD compiler (the shell's `with-build-compiler`),
  # against build-stage units (`store/build/<platform>/`), and the shell has
  # to provide those, or cabal rebuilds every `setup-depends` from source
  # (#1388).  stable-haskell `-target` cross plans are two-stage anyway; a
  # mainline cross shell plans in two stages because `pkg` has a custom
  # setup, as its slices do.
  #
  # Covered: ghcjs, and for ghc914-sh musl64 (whose host and build
  # platform dirs have the same name).  Not covered:
  # * mainline musl64 on x86_64: the fork cabal does not count it as a
  #   cross build ("there is no build machine because the build is not
  #   cross-compiling"), and the shell's cabal computes other ids for the
  #   host libraries than the slices', with or without a build compiler.
  # * mingwW64, whose ghc914-sh shell fails the host-stage solve before
  #   getting this far (the store's `time` is "broken, missing dependency
  #   Win32", on master too).
  # * the v1 shell: its (mainline) cabal can only compile the setup with
  #   the cross compiler.
  compiler = buildPackages.haskell-nix.compiler.${compiler-nix-name};
  isStableHaskell = compiler.isStableHaskell or false;
  crossSetupDisabled =
    !(stdenv.hostPlatform.isGhcjs
      || (isStableHaskell
          && stdenv.hostPlatform.isMusl && stdenv.hostPlatform.isx86_64
          && !stdenv.buildPlatform.isMusl && stdenv.buildPlatform.isx86_64));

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

    nativeBuildInputs = envV2.nativeBuildInputs;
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

      # A mainline cross compiler is prefixed, and so is the cabal wrapper
      # that tells cabal about it.  (ghc914-sh is a `-target` compiler,
      # whose shell's cabal is plain `cabal`.)
      ${if isStableHaskell then "" else targetPrefix}cabal v2-build -v2 lib:pkg 2>&1 | tee build.log

      # Only `pkg` itself may be built: everything else, the setup's
      # dependencies included, comes from the shell's store.  (A plan line
      # may carry its machine: ` - build:hashable-1.5.1.0 (lib) ...`.)
      if grep -E "^ - ((build|host):)?[A-Za-z][A-Za-z0-9-]*-[0-9][0-9.]* \(" build.log \
         | grep -vE "^ - ((build|host):)?pkg-0.1.0.0 "; then
        echo "FAIL: cabal planned the packages above from source instead of reusing the shell's" >&2
        exit 1
      fi

      # cabal compiled the `Setup` with the build compiler (the shell's
      # `with-build-compiler`), so it is a build machine executable and
      # runs here.
      # (Not `grep -q` in the pipeline: it stops at the first match, and
      # under pipefail the first grep's broken pipe then fails the test.)
      buildCompiler=${toString envV2.buildCompiler}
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

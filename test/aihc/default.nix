# AIHC projects (`project { compiler-nix-name = "aihc"; }`, see
# lib/aihc-project.nix), built from their aihc.lock files.
#
# The locks were planned with aihc 1.4.1: core entries for the core libraries
# embedded in aihc, Hackage entries (taken from aihc's own happy lock) with
# the archive and cabal-file hashes that become fixed-output fetches.  To
# plan a lock again, run the project's `aihcLock.update` app.
#
# aihc does not depend on the GHC under test, so `compiler-nix-name` is
# unused; every compiler's test set evaluates to the same derivations.
{ stdenv, lib, haskell-nix, pkgsCross, testSrc, compiler-nix-name, evalPackages, evalSystem }:

let
  hello = haskell-nix.project {
    compiler-nix-name = "aihc";
    src = testSrc "aihc/hello";
    inherit evalSystem;
  };

  deps = haskell-nix.project {
    compiler-nix-name = "aihc";
    src = testSrc "aihc/deps";
    inherit evalSystem;
  };

  # A library and a test suite.
  libTest = haskell-nix.project {
    compiler-nix-name = "aihc";
    src = testSrc "aihc/lib-test";
    inherit evalSystem;
  };

  # A `lockFile` that is not the aihc.lock of `src` (which has none): the
  # build must use it too, not just the evaluation.
  separateLock = haskell-nix.project {
    compiler-nix-name = "aihc";
    src = haskell-nix.haskellLib.cleanSourceWith {
      src = testSrc "aihc/hello";
      filter = path: _: baseNameOf path != "aihc.lock";
    };
    lockFile = ./hello/aihc.lock;
    inherit evalSystem;
  };

  # aihc built from source by GHC (`haskell-nix.aihcFromSource`).
  aihcFromSource = haskell-nix.aihcFromSourceFor.${evalSystem};
  helloFromSource = haskell-nix.project {
    compiler-nix-name = "aihc";
    src = testSrc "aihc/hello";
    aihcFromSource = true;
    inherit evalSystem;
  };

  depsOutput = ''[("brown",1),("dog",1),("end",1),("fox",1),("jumps",1),("lazy",1),("over",1),("quick",1),("the",3)]'';

  # Fails at evaluation: the lock has no plan for this platform.
  missingSection = haskell-nix.project {
    compiler-nix-name = "aihc";
    src = testSrc "aihc/hello";
    lockFile = ./missing-section.lock;
    inherit evalSystem;
  };

  # Fails at evaluation: a cabal project option.
  unsupportedOption = haskell-nix.project {
    compiler-nix-name = "aihc";
    src = testSrc "aihc/hello";
    index-state = "2026-12-01T00:00:00Z";
    inherit evalSystem;
  };

  # Fails at evaluation: a Hackage entry of the lock depends on a local
  # package, which haskell.nix cannot build.
  localDependency = haskell-nix.project {
    compiler-nix-name = "aihc";
    src = testSrc "aihc/hello";
    lockFile = ./local-dep.lock;
    inherit evalSystem;
  };

  # Fails at evaluation: cross compilation is not supported.
  crossPackage = pkgsCross.aarch64-multiplatform.haskell-nix.aihcPackage {
    name = "aihc-hello";
    src = testSrc "aihc/hello";
  };

  fails = x: !(builtins.tryEval (builtins.seq x.drvPath null)).success;

  # The shell has aihc and a store with every locked dependency, so a plain
  # `aihc build` works offline in it.
  shellTest = deps.shell.overrideAttrs (_: {
    name = "aihc-shell-test";
    buildCommand = ''
      export HOME=$TMPDIR TERM=dumb LANG=C.UTF-8 LC_ALL=C.UTF-8
      export AIHC_CACHE_HOME=$TMPDIR/aihc-shell
      eval "$shellHook"
      cp -R --no-preserve=mode ${testSrc "aihc/deps"} $TMPDIR/src
      cd $TMPDIR/src
      # -O1 is the project's `buildFlags`, which the store entries were built
      # with: the dependencies must come from the store, not be rebuilt.
      # Going to another project's shell and back must give this project's
      # store again.
      eval "${hello.shell.shellHook}"
      eval "$shellHook"
      aihc build . -O1 --locked --offline --build-root $TMPDIR/build --output $TMPDIR/bin 2>&1 | tee $TMPDIR/log
      if grep -E '^build +(containers|mtl|aihc-base)-' $TMPDIR/log; then
        echo "the shell rebuilt a dependency that its store has" >&2
        exit 1
      fi
      [ "$($TMPDIR/bin/aihc-deps)" = '${depsOutput}' ]
      touch $out
    '';
  });

in lib.recurseIntoAttrs {
  # aihc generates native code for these systems only, and AIHC projects
  # do not cross compile (musl64 on glibc included, which
  # `haskellLib.isCrossHost` does not count).
  meta.disabled = stdenv.hostPlatform != stdenv.buildPlatform
    || !builtins.elem stdenv.hostPlatform.system [ "aarch64-darwin" "x86_64-linux" ];

  inherit shellTest;

  run = stdenv.mkDerivation {
    name = "aihc-test";

    buildCommand =
      assert lib.assertMsg (fails missingSection.hsPkgs.aihc-hello.components.exes.aihc-hello)
        "a lock without a plan for the platform should fail to evaluate";
      assert lib.assertMsg (fails unsupportedOption.hsPkgs.aihc-hello.components.exes.aihc-hello)
        "an AIHC project with a cabal project option should fail to evaluate";
      assert lib.assertMsg (fails localDependency.hsPkgs.aihc-hello.components.exes.aihc-hello)
        "a lock with a Hackage entry that depends on a local package should fail to evaluate";
      assert lib.assertMsg (fails crossPackage)
        "a cross aihcPackage should fail to evaluate";
      assert lib.assertMsg (libTest.hsPkgs.aihc-lib-test.components.exes ? GreetTool)
        "the mixed-case executable of a CRLF .cabal file should be a component";
      ''
      printf "checking the aihc hello world... " >& 2
      [ "$(${hello.hsPkgs.aihc-hello.components.exes.aihc-hello.exePath})" = "Hello from AIHC" ]
      echo ok >& 2

      printf "checking a lockFile that is not in the source... " >& 2
      [ "$(${separateLock.hsPkgs.aihc-hello.components.exes.aihc-hello.exePath})" = "Hello from AIHC" ]
      echo ok >& 2

      printf "checking aihc built from source... " >& 2
      ${aihcFromSource}/bin/aihc --version | grep -F 'aihc ${haskell-nix.aihc-bin.version}'
      [ "$(${helloFromSource.hsPkgs.aihc-hello.components.exes.aihc-hello.exePath})" = "Hello from AIHC" ]
      echo ok >& 2

      printf "checking the aihc build with containers and mtl... " >& 2
      [ "$(${deps.hsPkgs.aihc-deps.components.exes.aihc-deps.exePath})" = '${depsOutput}' ]
      echo ok >& 2

      printf "checking the flake outputs... " >& 2
      [ "$(${deps.flake'.packages."aihc-deps:exe:aihc-deps"}/bin/aihc-deps)" = '${depsOutput}' ]
      [ -x ${deps.flake'.apps.aihc-lock-update.program} ]
      echo ok >& 2

      printf "checking a library and a test suite... " >& 2
      [ -d ${libTest.hsPkgs.aihc-lib-test.components.library}/*/aihc-lib-test-0.1.0.0 ]
      grep -q 'greet-test passed' ${libTest.flake'.checks."aihc-lib-test:test:greet-test"}
      [ "$(${libTest.hsPkgs.aihc-lib-test.components.exes.GreetTool.exePath})" = "Hello, GreetTool!" ]
      echo ok >& 2

      printf "checking that no output has a build cache... " >& 2
      for p in ${lib.concatStringsSep " " (lib.unique (builtins.attrValues deps.aihcLock.packages))} ${libTest.hsPkgs.aihc-lib-test.components.library}; do
        [ ! -e $p/cas ]
      done
      echo ok >& 2

      touch $out
    '';

    passthru = {
      inherit hello deps libTest separateLock aihcFromSource helloFromSource;
    };
  };
}

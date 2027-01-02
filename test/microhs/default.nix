# MicroHs (overlays/microhs.nix).
#
#   * `hello` compiles and runs a program with `haskell-nix.microhs`.
#   * `no-implicit-prelude` checks -XNoImplicitPrelude on the command line
#     (augustss/MicroHs#609 and our extensions of it, see the patch): a module
#     can import its own `map` without it clashing with the Prelude's, a
#     Prelude name it does not import is undefined, every module compiled
#     from source gets it (named on the command line in either order, or only
#     imported), a saved (-C) cache entry compiled without the flag is not
#     reused with it, and --interactive honours it.
#   * `package` builds a Cabal package (a library and an executable using it,
#     with `split` from Hackage) with `microhsPackage` and runs the executable.
#   * `package-no-implicit-prelude` builds and runs a package with
#     `mhs-options: -XNoImplicitPrelude` whose exposed modules import one
#     another, whose library and executable have other-modules, and whose
#     library uses its Paths_ module.
#   * `package-microhs` checks, at evaluation, that a `microhsPackage` built
#     with another MicroHs gets that MicroHs's ghc-compat and refuses
#     dependencies built with a different one.
#   * `project` builds the same kind of package as `package`, but as a
#     `cabalProject'` with `compiler-nix-name = "mhs"`: planned by
#     make-install-plan and built component by component with `Setup --mhs`
#     (builderVersion 1).  `project-v2` builds it with the v2 builder's
#     `cabal v2-build --mhs` slices.
#     Its library has a `!impl(mhs)` dependency that does not exist, so the
#     package expressions must see `impl(mhs)` true.  Its test-suite runs as
#     a check.
#
# None of this depends on the GHC under test, so it runs for one compiler only.
# MicroHs is native only: under a cross nixpkgs the overlay throws, and
# `cross-refused` checks that it does.
{ stdenv, lib, haskell-nix, buildPackages, testSrc, compiler-nix-name, evalPackages }:

let
  inherit (haskell-nix) microhs microhsPackage microhsHackagePackage microhsHackage;

  isCross = stdenv.hostPlatform != stdenv.buildPlatform;

  src = testSrc "microhs";

  split = microhsHackagePackage {
    name = "split";
    version = "0.2.5";
  };

  pkg = microhsPackage {
    src = testSrc "microhs/pkg";
    pname = "microhs-test";
    version = "0.1.0.0";
    depends = [ microhsHackage.ghc-compat split ];
  };

  pkgNoPrelude = microhsPackage {
    src = testSrc "microhs/pkg-noprelude";
    pname = "microhs-noprelude";
    version = "0.1.0.0";
  };

  # A different MicroHs derivation (only evaluated, never built here).
  otherMicrohs = microhs.override { doCheck = false; };
  otherPkg = microhsPackage {
    src = testSrc "microhs/pkg-noprelude";
    microhs = otherMicrohs;
  };
  mixedPkg = microhsPackage {
    src = testSrc "microhs/pkg-noprelude";
    microhs = otherMicrohs;
    depends = [ microhsHackage.ghc-compat ];
  };

  mhsProject = builderVersion: haskell-nix.cabalProject' {
    src = testSrc "microhs/project";
    compiler-nix-name = "mhs";
    inherit builderVersion evalPackages;
  };

  projectTest = builderVersion:
    let project = mhsProject builderVersion;
        exe = project.hsPkgs.microhs-project.components.exes.microhs-project;
        check = project.hsPkgs.microhs-project.checks.microhs-project-test;
    in stdenv.mkDerivation {
      name = "microhs-project-v${toString builderVersion}";
      buildCommand = ''
        [ "$(${exe}/bin/microhs-project)" = '["mhs","cabal","nix"]' ]
        grep -q "microhs-project-test OK" ${check}/test-stdout
        touch $out
      '';
      passthru = { inherit project; };
    };

  # mhs keeps its compilation cache under $HOME.
  mhsTest = name: script: stdenv.mkDerivation {
    inherit name src;
    nativeBuildInputs = [ microhs ];
    dontConfigure = true;
    dontInstall = true;
    buildPhase = ''
      export HOME=$TMPDIR
      ${script}
      touch $out
    '';
  };

  # `cmd` must fail with `msg` on stderr.
  mustFail = cmd: msg: ''
    if ${cmd} 2> err; then
      echo "succeeded, but should have failed: ${cmd}" >&2
      exit 1
    fi
    grep -q ${lib.escapeShellArg msg} err || { cat err >&2; exit 1; }
  '';

in lib.recurseIntoAttrs ({
  meta.disabled = compiler-nix-name != haskell-nix.resolve-compiler-name "ghc96";
} // (if isCross then {
  cross-refused =
    assert !(builtins.tryEval microhs.drvPath).success;
    assert !(builtins.tryEval pkg.drvPath).success;
    assert !(builtins.tryEval (mhsProject 1).plan-nix.drvPath).success;
    buildPackages.runCommand "microhs-cross-refused" {} "touch $out";
} else {
  hello = mhsTest "microhs-hello" ''
    mhs Hello.hs -ohello
    [ "$(./hello)" = "Hello from MicroHs" ]
  '';

  no-implicit-prelude = mhsTest "microhs-no-implicit-prelude" ''
    mhs -XNoImplicitPrelude UseMine.hs -ousemine
    [ "$(./usemine)" = "UseMine OK" ]
    # Without the flag the Prelude's map is there too.
    ${mustFail "mhs UseMine.hs -ousemine2" "ambiguous value: map"}

    ${mustFail "mhs -XNoImplicitPrelude NoPreludeUndefined.hs -oundefined" "undefined value: print"}
    mhs NoPreludeUndefined.hs -odefined
    [ "$(./defined)" = "()" ]

    # Every module on the command line, whichever is reached first.
    mhs -XNoImplicitPrelude -fno-code TopA TopB
    mhs -XNoImplicitPrelude -fno-code TopB TopA
    # And every module compiled from source, also one only imported.
    mhs -XNoImplicitPrelude -fno-code TopA

    # A saved cache entry compiled with the Prelude is not reused without it.
    mhs -Cmode.mhscache NoPreludeUndefined -ocached
    [ "$(./cached)" = "()" ]
    ${mustFail "mhs -Cmode.mhscache -XNoImplicitPrelude NoPreludeUndefined -ocached2" "undefined value: print"}

    # The modules named for --interactive are command-line modules too.
    ires=$(printf 'main\n:quit\n' | mhs -q --stdin -XNoImplicitPrelude --interactive UseMine 2>&1)
    echo "$ires" | grep -q "UseMine OK" || { echo "$ires" >&2; exit 1; }
  '';

  package = stdenv.mkDerivation {
    name = "microhs-package";
    buildCommand = ''
      [ "$(${pkg}/bin/microhs-test)" = '["mhs","mcabal","nix"]' ]
      [ -f ${pkg}/${microhs.pkgDbSubdir}/packages/microhs-test-0.1.0.0.pkg ]
      touch $out
    '';
    passthru = { inherit pkg split; };
  };

  project = projectTest 1;
  project-v2 = projectTest 2;

  package-no-implicit-prelude = stdenv.mkDerivation {
    name = "microhs-package-no-implicit-prelude";
    buildCommand = ''
      [ -f ${pkgNoPrelude}/${microhs.pkgDbSubdir}/packages/microhs-noprelude-0.1.0.0.pkg ]
      [ "$(${pkgNoPrelude}/bin/microhs-noprelude)" = "NP.B NP.Hidden" ]
      touch $out
    '';
  };

  package-microhs =
    let ghcCompatOf = p: lib.findFirst (d: lib.hasPrefix "ghc-compat-" d.name) null
          (lib.tail p.passthru.mhsPackageClosure);
    in
    assert (ghcCompatOf otherPkg).passthru.microhs.outPath == otherMicrohs.outPath;
    assert (ghcCompatOf pkg).passthru.microhs.outPath == microhs.outPath;
    assert !(builtins.tryEval mixedPkg.drvPath).success;
    buildPackages.runCommand "microhs-package-microhs" {} "touch $out";
}))

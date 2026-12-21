# MicroHs (overlays/microhs.nix).
#
#   * `hello` compiles and runs a program with `haskell-nix.microhs`.
#   * `no-implicit-prelude` checks augustss/MicroHs#609: with -XNoImplicitPrelude
#     on the command line a module can define its own `map`, and a Prelude
#     name it does not import is undefined.
#   * `package` builds a Cabal package (a library and an executable using it,
#     with `split` from Hackage) with `microhsPackage` and runs the executable.
#
# None of this depends on the GHC under test, so it runs for one compiler only,
# and only natively (MicroHs is built for the build platform here).
{ stdenv, lib, haskell-nix, testSrc, compiler-nix-name, evalPackages }:

let
  inherit (haskell-nix) microhs microhsPackage microhsHackagePackage microhsHackage;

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

in lib.recurseIntoAttrs {
  meta.disabled = stdenv.hostPlatform != stdenv.buildPlatform
    || compiler-nix-name != haskell-nix.resolve-compiler-name "ghc96";

  hello = mhsTest "microhs-hello" ''
    mhs Hello.hs -ohello
    [ "$(./hello)" = "Hello from MicroHs" ]
  '';

  no-implicit-prelude = mhsTest "microhs-no-implicit-prelude" ''
    mhs -XNoImplicitPrelude NoPrelude.hs -onoprelude
    [ "$(./noprelude)" = "NoImplicitPrelude OK" ]

    if mhs -XNoImplicitPrelude NoPreludeUndefined.hs -oundefined 2> err; then
      echo "NoPreludeUndefined.hs compiled with -XNoImplicitPrelude" >&2
      exit 1
    fi
    grep -q "undefined value: print" err || { cat err >&2; exit 1; }

    # ... and without the flag the Prelude is there as usual.
    mhs NoPreludeUndefined.hs -odefined
    [ "$(./defined)" = "()" ]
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
}

# The `.small` compiler variant (no profiling libraries, no Haddock docs):
# builds and runs a program, refuses `-prof` cleanly, and contains no
# profiling files.  For a hadrian GHC `.small` is its split build's `out`
# output (see `splitOutputs` in compiler/ghc/default.nix), so it costs no
# extra build; it must then not refer to the `prof` or `doc` outputs.
{ stdenv, lib, buildPackages, compiler-nix-name, haskellLib
, ...  # the rest of what `callTest` passes (testSrc, evalPackages, ...)
}:

let
  ghc = buildPackages.haskell-nix.compiler.${compiler-nix-name};
  small = ghc.small;
  exe = "${small}/bin/${small.targetPrefix}ghc";
  split = ghc ? split-build;
in stdenv.mkDerivation {
  name = "ghc-small-test";
  # The paths `.small` refers to, to check that `prof` and `doc` are not
  # among them.
  ${if split then "exportReferencesGraph" else null} = [ "small-closure" small ];
  buildCommand = ''
    cat > Main.hs <<'EOF'
    main :: IO ()
    main = putStrLn "hello from a small GHC"
    EOF
    ${exe} -v0 Main.hs -o hello
    ./hello | tee $out
    [ "$(./hello)" = "hello from a small GHC" ]

    # No profiling libraries: `-prof` must fail, and say why.
    if ${exe} -v0 -prof -fforce-recomp Main.hs -o hello-prof > prof.err 2>&1; then
      echo "-prof unexpectedly succeeded" >&2
      exit 1
    fi
    cat prof.err
    grep -q "profiling" prof.err

    if [ -n "$(find ${small}/ -name '*.p_hi' -print -quit)" ]; then
      echo "profiling files in ${small}" >&2
      exit 1
    fi
  '' + lib.optionalString split ''
    for p in ${ghc.split-build.prof} ${ghc.split-build.doc}; do
      if grep -qx "$p" small-closure; then
        echo "${small} refers to $p" >&2
        exit 1
      fi
    done
  '';
  meta.disabled =
    haskellLib.isCrossHost
    || stdenv.hostPlatform != stdenv.buildPlatform
    || lib.hasSuffix "-sh" compiler-nix-name
    || builtins.compareVersions ghc.version "9.4" < 0;
}

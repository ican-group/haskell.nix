# The `.small` compiler variant (no profiling libraries, no Haddock docs):
# builds and runs a program, refuses `-prof` cleanly, and lists no profiled
# RTS ways.  Only for one native hadrian GHC (9.14), since each `.small` is a
# complete GHC build.
{ stdenv, lib, buildPackages, compiler-nix-name, haskellLib
, ...  # the rest of what `callTest` passes (testSrc, evalPackages, ...)
}:

let
  ghc = buildPackages.haskell-nix.compiler.${compiler-nix-name};
  small = ghc.small;
  exe = "${small}/bin/${small.targetPrefix}ghc";
in stdenv.mkDerivation {
  name = "ghc-small-test";
  buildCommand = ''
    cat > Main.hs <<'EOF'
    main :: IO ()
    main = putStrLn "hello from a small GHC"
    EOF
    ${exe} -v0 Main.hs -o hello
    ./hello | tee $out
    [ "$(./hello)" = "hello from a small GHC" ]

    # No profiling libraries: `-prof` must fail, and say why.
    if ${exe} -v0 -prof -fforce-recomp Main.hs -o hello-prof 2> prof.err; then
      echo "-prof unexpectedly succeeded" >&2
      exit 1
    fi
    cat prof.err
    grep -q "p_hi\|profiling" prof.err

    # No profiled RTS ways advertised.
    ${exe} --info | grep '"RTS ways"' | tee -a $out
    if ${exe} --info | grep '"RTS ways"' | grep -qw 'p\|thr_p'; then
      echo "profiled RTS ways still listed" >&2
      exit 1
    fi
  '';
  meta.disabled =
    haskellLib.isCrossHost
    || stdenv.hostPlatform != stdenv.buildPlatform
    || lib.hasSuffix "-sh" compiler-nix-name
    || lib.hasSuffix "llvm" compiler-nix-name
    || builtins.compareVersions ghc.version "9.14" < 0
    || builtins.compareVersions ghc.version "9.15" >= 0;
}

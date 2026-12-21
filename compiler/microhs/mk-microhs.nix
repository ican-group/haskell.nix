# mkMicroHs: build MicroHs (mhs, mcabal, cpphs and its base package) from a
# source tree plus patches, installed in mcabal's CABALDIR layout:
#
#   $out/bin/{mhs,mcabal,mhs-lsp}
#   $out/libexec/cpphs
#   $out/mhs-<version>/...          (base and friends, mhs.conf, runtime)
#
# `make install` builds the C bootstrap `mhs` from the committed
# generated/mhs.c, so a patch that changes the compiler's Haskell source has
# no effect until mhs compiles itself.  With `selfCompile = true` the stage-0
# mhs compiles `MicroHs.Main` from the (patched) source and the result
# replaces $out/bin/mhs.  `stage0Shim` is an extra directory put on the
# stage-0 search path ahead of lib/ (stable-haskell/ghc#207 needs the
# upstream GHC/Generics.hs there, as its patched one only the patched mhs can
# compile).
#
# Shaped so it can be shared with the plain `haskell-nix.microhs` package; the
# ghc914-sh MicroHs boot (overlays/stable-haskell-mhs.nix) is one caller.
{ lib, stdenv, gmp ? null }:
{ src
, version
, patches ? []
, pname ? "microhs"
, selfCompile ? false
, stage0Shim ? null
  # Extra C flags for the self-compiled mhs link (e.g. a big main stack).
, selfLinkFlags ? (if stdenv.hostPlatform.isDarwin
                   then [ "-Wl,-stack_size,0x20000000" ]
                   else [ "-Wl,-z,stack-size=536870912" ])
, extraSelfCFlags ? [ "-DHEAP_CELLS=350000000" "-DSTACK_SIZE=32000000" ]
, passthru ? {}
}:
stdenv.mkDerivation {
  inherit pname version src patches;

  # The Makefile and bin/install use plain `cc`; stdenv provides one.
  dontConfigure = true;
  enableParallelBuilding = false;

  buildPhase = ''
    runHook preBuild
    export HOME=$TMPDIR
    make MCABAL=$out install
  '' + lib.optionalString selfCompile ''
    echo "=== self-compiling MicroHs.Main with the stage-0 mhs ==="
    MHSDIR=. ./bin/mhs +RTS -j -H150M -RTS -z -i -imhs -isrc \
      ${lib.optionalString (stage0Shim != null) "-i${stage0Shim}"} \
      -ilib -ilib/libmhs MicroHs.Main -ogenerated/mhs-patched.c
    cc -O3 ${lib.concatStringsSep " " selfLinkFlags} \
      ${lib.concatStringsSep " " extraSelfCFlags} \
      -Isrc/runtime -Isrc/runtime/unix \
      src/runtime/main.c src/runtime/eval.c src/runtime/eval_asm.S \
      generated/mhs-patched.c -lm -pthread -o $out/bin/mhs
  '' + ''
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    $out/bin/mhs --version
    test -x $out/bin/mcabal
    test -x $out/libexec/cpphs
    runHook postInstall
  '';

  # mhs embeds its install directory; keep the store path references.
  dontStrip = true;

  passthru = { inherit version; } // passthru;

  meta = {
    description = "MicroHs, a Haskell compiler implemented with combinators";
    homepage = "https://github.com/augustss/MicroHs";
    license = lib.licenses.asl20;
    platforms = lib.platforms.unix;
  };
}

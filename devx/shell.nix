# One devx shell: a `mkShell` with a (small) GHC, cabal and the common C
# libraries, and optionally the IOG libraries and tools and HLS/hlint.
# Ported from ican-group/devx's dynamic.nix, static.nix and cross-js.nix.
#
# `pkgs` is the package set of the shell's target: the native one, the musl
# one for `static` shells (a cross package set, so the musl C toolchain is
# set up the way haskell.nix builds static executables) or the JavaScript
# one for `js` shells.  `cabal` is built for the build machine in every case;
# for a cross shell a `cabal` wrapper points it at the target's compiler.
{ pkgs, name, ghc, cabal, target ? "native", iog ? null, tools ? [], libs ? [] }:
let
  inherit (pkgs) lib stdenv;
  buildPkgs = pkgs.buildPackages;
  cross = target != "native";
  prefix = ghc.targetPrefix or "";

  # Drop the Nix store references to system libraries from a macOS
  # executable, so it runs on a Mac without Nix.
  fixup-nix-deps = buildPkgs.writeShellApplication {
    name = "fixup-nix-deps";
    text = ''
      for nixlib in $(otool -L "$1" | awk '/nix\/store/{ print $1 }'); do
        case "$nixlib" in
          *libiconv.dylib)    install_name_tool -change "$nixlib" /usr/lib/libiconv.dylib   "$1" ;;
          *libiconv.2.dylib)  install_name_tool -change "$nixlib" /usr/lib/libiconv.2.dylib "$1" ;;
          *libffi.*.dylib)    install_name_tool -change "$nixlib" /usr/lib/libffi.dylib     "$1" ;;
          *libc++.*.dylib)    install_name_tool -change "$nixlib" /usr/lib/libc++.dylib     "$1" ;;
          *libz.dylib)        install_name_tool -change "$nixlib" /usr/lib/libz.dylib       "$1" ;;
          *libresolv.*.dylib) install_name_tool -change "$nixlib" /usr/lib/libresolv.dylib  "$1" ;;
          *) ;;
        esac
      done
    '';
  };

  # For a cross shell, `cabal` builds with the target's tools (and, for
  # `static`, links executables statically): see cabal-cross.sh.
  crossFlags = lib.concatStringsSep " " ([
    "--with-compiler=${prefix}ghc"
    "--with-hc-pkg=${prefix}ghc-pkg"
  ] ++ lib.optionals (target == "static") [
    "--with-hsc2hs=${prefix}hsc2hs"
    "--with-pkg-config=${prefix}pkg-config"
    "--enable-executable-static"
  ]);
  cabalForTarget = if !cross then cabal else buildPkgs.writeShellScriptBin "cabal"
    (builtins.replaceStrings [ "@cabal@" "@flags@" ] [ "${cabal}/bin/cabal" crossFlags ]
      (builtins.readFile ./cabal-cross.sh));
in
pkgs.mkShell {
  name = "devx-${name}";

  # curl only reads CURL_CA_BUNDLE (its built-in path is a placeholder), and
  # OpenSSL-based tools read SSL_CERT_FILE.
  CURL_CA_BUNDLE = "${buildPkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
  SSL_CERT_FILE = "${buildPkgs.cacert}/etc/ssl/certs/ca-bundle.crt";

  # What the shell is, for scripts (and devx/test/run.sh): the compiler
  # command and the kind of shell.
  DEVX_GHC = "${prefix}ghc";
  DEVX_TARGET = target;
  DEVX_IOG = lib.optionalString (iog != null) "1";
  DEVX_TOOLS = lib.concatMapStringsSep " " (t: t.exeName or (lib.getName t)) tools;

  nativeBuildInputs = [
    cabalForTarget
    ghc
    buildPkgs.curl
    buildPkgs.cacert
    pkgs.pkg-config
    buildPkgs.perl
    buildPkgs.which
  ] ++ tools
    ++ lib.optional (target == "js") buildPkgs.nodejs
    ++ lib.optional stdenv.buildPlatform.isDarwin fixup-nix-deps
    ++ lib.optionals (iog != null) iog.tools;

  # `libs`: the C libraries to link against (static ones for `static`).
  buildInputs = lib.optional (target != "js") stdenv.cc.cc.lib
    ++ libs
    ++ lib.optionals (iog != null) iog.libraries;

  shellHook = ''
    # A store of its own, so packages built in this shell (with its compiler
    # and C libraries) are not mixed with ones built outside it.
    export CABAL_DIR=$HOME/.cabal-devx${lib.optionalString cross "-${target}"}
  '' + lib.optionalString (target == "js") ''
    # emcc keeps its cache in EM_CACHE, and nixpkgs' wrapper defaults that to
    # a fixed directory under /tmp (/tmp/_cache when emcc is run by absolute
    # path).  Whichever user creates it first owns it, so emcc fails for
    # everyone else -- every other build user on a darwin Hydra builder,
    # where the sandbox shares /tmp.  Use a writable copy of emscripten's
    # cache instead, as haskell.nix's ghcjs shells do (modules/shell.nix).
    if [ -z "''${EM_CACHE:-}" ]; then
      EM_CACHE=$(mktemp -d -t emcache-devx-XXXXXX)
      if [ -d ${pkgs.pkgsBuildBuild.emscripten}/share/emscripten/cache ]; then
        cp -r ${pkgs.pkgsBuildBuild.emscripten}/share/emscripten/cache/. "$EM_CACHE"
        chmod -R u+w "$EM_CACHE"
      fi
      export EM_CACHE
    fi
  '' + lib.optionalString stdenv.buildPlatform.isDarwin ''
    # Some packages load libcrypto with dlopen.
    export DYLD_LIBRARY_PATH="${lib.getLib buildPkgs.openssl}/lib"
  '';

  passthru = { inherit ghc cabal iog tools target; };
}

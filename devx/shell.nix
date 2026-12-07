# One devx shell: a `mkShell` with a (small) GHC, cabal and the common C
# libraries, plus the IOG libraries and tools for `-iog` shells.  Ported from
# ican-group/devx's dynamic.nix.
{ pkgs, name, ghc, cabal, iog ? null }:
let
  inherit (pkgs) lib stdenv;

  # Drop the Nix store references to system libraries from a macOS
  # executable, so it runs on a Mac without Nix.
  fixup-nix-deps = pkgs.writeShellApplication {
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
in
pkgs.mkShell {
  name = "devx-${name}";

  # curl only reads CURL_CA_BUNDLE (its built-in path is a placeholder), and
  # OpenSSL-based tools read SSL_CERT_FILE.
  CURL_CA_BUNDLE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
  SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";

  buildInputs = [
    cabal
    ghc
    # libstdc++ / libc++ for packages with C++ code: GHC links them but does
    # not find them on its own.
    stdenv.cc.cc.lib
    pkgs.curl
    pkgs.cacert
    pkgs.openssl
    pkgs.pcre2
    pkgs.pkg-config
    pkgs.perl
    pkgs.which
    pkgs.zlib
  ] ++ lib.optional stdenv.hostPlatform.isDarwin fixup-nix-deps
    ++ lib.optionals (iog != null) iog.buildInputs;

  shellHook = ''
    # A store of its own, so packages built in this shell (with its compiler
    # and C libraries) are not mixed with ones built outside it.
    export CABAL_DIR=$HOME/.cabal-devx
  '' + lib.optionalString stdenv.hostPlatform.isDarwin ''
    # Some packages load libcrypto with dlopen.
    export DYLD_LIBRARY_PATH="${lib.getLib pkgs.openssl}/lib"
  '';

  passthru = { inherit ghc cabal iog; };
}

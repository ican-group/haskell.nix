# iOS: haskell.nix has no iOS cross target, so (as simplex-chat does) the
# library is built by the native aarch64-darwin GHC with the cabal flag `ios`,
# linked with `ghc -staticlib` into one archive, and the Mach-O platform of
# every object is then rewritten from macOS to iOS with mac2ios.
#
# Before the rewrite the archive still links on macOS: a small C driver uses
# the C ABI (include/confluence.h) to replay the golden self-test, which
# proves the exports, the RTS start-up and the RGBA renderer.
#
# CPU baseline: the hadrian aarch64-darwin GHCs build their C code for
# apple-a7 (compiler/ghc/default.nix), the oldest 64-bit iPhone, and so do we
# (cc-options in confluence.cabal, NIX_CFLAGS_COMPILE for libffi and gmp).
# ghc914-sh does not (its RTS C code targets the M1 and may use LSE atomics,
# which older iPhones lack); `ios-library` reports that, and fails only for
# the compilers that should be clean.
{ stdenv, lib, haskellLib, project, compiler-nix-name, expected, llvmStrip, sizeReport, ... }:

let
  pkgs = project.pkgs;
  inherit (pkgs) buildPackages;

  enabled = stdenv.hostPlatform.isDarwin && stdenv.hostPlatform.isAarch64
    && !haskellLib.isCrossHost;

  # Code these compilers build needs an A12 (iPhone XS) or newer, so
  # ios-library only counts the newer instructions:
  #   * ghc914-sh compiles its C code (RTS, `base`'s cbits) for the build
  #     machine rather than for apple-a7;
  #   * GHC's LLVM backend targets `arm64-apple-darwin` with
  #     `+v8.3a +lse +rcpc` (its llvm-targets file), and the llvm GHCs build
  #     their own libraries with it.
  a12Only = lib.hasSuffix "-sh" compiler-nix-name
    || lib.hasSuffix "llvm" compiler-nix-name;

  # Cabal sees os(osx) here; the flag picks platform/ios and the exports.
  iosProject = project.appendModule {
    cabalProjectLocal = ''
      package confluence
        flags: +ios
    '';
  };

  builderVersion = iosProject.pkg-set.config.builderVersion;

  library = iosProject.hsPkgs.confluence.components.library;

  # A compiler that sees the library: v1's ghcWithPackages.  The v2 builder
  # has no ghcWithPackages (it is v1 shellFor machinery), so there the
  # slice's package databases are passed to the plain compiler (below).
  ghcWith = if builderVersion == 1
    then iosProject.ghcWithPackages (ps: [ ps.confluence ])
    else iosProject.pkg-set.config.ghc.package;

  # nixpkgs builds these for the Mac's default CPU (apple-m1); match the GHC
  # libraries' apple-a7 baseline.  Use the cc-wrapper's per-platform
  # variable, as a package may set `NIX_CFLAGS_COMPILE` itself.
  a7 = drv: drv.overrideAttrs (old: {
    "NIX_CFLAGS_COMPILE_${stdenv.cc.suffixSalt}" =
      (old."NIX_CFLAGS_COMPILE_${stdenv.cc.suffixSalt}" or "") + " -mcpu=apple-a7";
  });
  libffiStatic = a7 (pkgs.libffi.overrideAttrs (_: { dontDisableStatic = true; }));
  gmpStatic = a7 (pkgs.gmp6.override { withStatic = true; });

  # zw3rk/mobile-core-tools: rewrites LC_BUILD_VERSION (and the legacy
  # LC_VERSION_MIN_*) of each object in an archive from macOS to iOS.
  mac2ios = buildPackages.stdenv.mkDerivation {
    pname = "mac2ios";
    version = "2026-10-20";
    src = buildPackages.fetchFromGitHub {
      owner = "zw3rk";
      repo = "mobile-core-tools";
      rev = "209afb24c5cb11203085e07e82ca6a119327ab03";
      hash = "sha256-iLV5LDOMl9oGGxPiy2XqG/GsCGE9vMt8587cdJz7NoA=";
    };
    buildFlags = [ "all" ];
    installPhase = ''
      mkdir -p $out/bin
      cp mac2ios $out/bin/
    '';
  };

  otool = "${buildPackages.cctools}/bin/otool";

  # libconfluence.a (macOS-tagged) plus the C libraries the GHC runtime
  # needs, and `link-flags`: what an app must link besides the archives.
  staticlib = stdenv.mkDerivation {
    name = "confluence-ios-staticlib";
    nativeBuildInputs = [ ghcWith ];
    buildCommand = ''
      ghc=${ghcWith}/bin/ghc
      ghcpkg=${ghcWith}/bin/ghc-pkg
      # Package databases for ghc and for ghc-pkg.
      dbs=() pkgdbs=()
    '' + lib.optionalString (builderVersion != 1) ''
      # The slice's dependencies are composed in its `.store` (empty when
      # they are all the compiler's); its own unit is in its own store, whose database has no package.cache, so copy
      # those registrations into a fresh database (resolving `''${pkgroot}`).
      mkdir own.conf.d
      for d in ${library}/store/host/*/package.conf.d; do
        for c in $d/*.conf; do
          sed 's|''${pkgroot}|'"$(dirname $d)"'|g' $c > own.conf.d/$(basename $c)
        done
      done
      $ghcpkg --package-db=$PWD/own.conf.d recache
      # A ghc-pkg query reads only the databases named, so name the global
      # one too.
      pkgdbs=(--global)
      for d in ${library.store}/host/*/package.conf.d $PWD/own.conf.d; do
        if [ -d "$d" ]; then
          dbs+=(-package-db "$d") pkgdbs+=(--package-db="$d")
        fi
      done
      echo "package dbs: ''${dbs[*]}"
    '' + ''
      # The closure of the confluence unit, for its extra-libraries.
      field() {
        $ghcpkg "''${pkgdbs[@]}" field --ipid "$1" "$2" --simple-output \
          || { echo "ghc-pkg: no $2 for $1" >&2; exit 1; }
      }
      todo=($($ghcpkg "''${pkgdbs[@]}" field confluence id --simple-output))
      declare -A seen=()
      extras=""
      while [ ''${#todo[@]} -gt 0 ]; do
        u=''${todo[0]}
        todo=("''${todo[@]:1}")
        [ -z "''${seen[$u]:-}" ] || continue
        seen[$u]=1
        extras="$extras $(field "$u" extra-libraries)"
        todo+=($(field "$u" depends))
      done
      echo "units: ''${!seen[*]}"
      echo "extra-libraries:$extras"

      mkdir -p $out/lib
      # A source file makes ghc do the final link; it must not need Prelude.
      printf '{-# LANGUAGE NoImplicitPrelude #-}\nmodule Bundle () where\n' > Bundle.hs
      HOME=$TMPDIR $ghc "''${dbs[@]}" -staticlib -threaded -no-hs-main \
        -hide-all-packages -package confluence Bundle.hs -o $out/lib/libconfluence.a

      flags=""
      for l in $(echo $extras | tr ' ' '\n' | sort -u); do
        case $l in
          ffi) cp ${libffiStatic}/lib/libffi.a $out/lib/ ;;
          gmp) cp ${gmpStatic}/lib/libgmp.a $out/lib/ ;;
          # Part of libSystem.
          m|dl|pthread|c) ;;
          *) flags="$flags -l$l" ;;
        esac
      done
      # The runtime refers to some base symbols only through `-u` linker
      # options (Note [Undefined symbols in the RTS]); an app link needs them.
      for o in $($ghcpkg "''${pkgdbs[@]}" field rts ld-options --simple-output || true); do
        case $o in
          -Wl,-u,*) flags="$flags $o" ;;
        esac
      done
      echo $flags > $out/link-flags
      echo "link flags: $flags"
      chmod -R u+w $out/lib
    '';
  };

  # The C driver, linked against the macOS-tagged archives.
  driver = stdenv.mkDerivation {
    name = "confluence-ios-driver";
    buildCommand = ''
      mkdir -p $out/bin
      $CC -O1 -I${../include} ${../hosts/ios/driver.c} -o $out/bin/driver \
        ${staticlib}/lib/*.a $(cat ${staticlib}/link-flags)
    '';
  };

in lib.optionalAttrs enabled {
  # The driver replays the golden self-test through the C ABI; its output
  # must equal it.
  ios-driver = stdenv.mkDerivation {
    name = "confluence-ios-driver-run";
    buildCommand = ''
      ${driver}/bin/driver ${expected} > actual
      diff -u ${expected} actual
      touch $out
    '';
  };

  # The download: the archives retagged for iOS, the header, the link flags
  # and the host app sources.
  ios-library = stdenv.mkDerivation {
    name = "confluence-ios";
    nativeBuildInputs = [ buildPackages.zip ];
    passthru = { inherit staticlib driver mac2ios iosProject; };
    buildCommand = ''
      mkdir -p confluence-ios/lib confluence-ios/include
      cp ${staticlib}/lib/*.a confluence-ios/lib/
      cp ${staticlib}/link-flags confluence-ios/
      cp ${../include/confluence.h} confluence-ios/include/confluence.h
      cp -r ${../hosts/ios} confluence-ios/host
      cp ${../hosts/ios/README.md} confluence-ios/README.md
      chmod -R u+w confluence-ios

      lse=0
      for a in confluence-ios/lib/*.a; do
        ${mac2ios}/bin/mac2ios $a
        # Every Mach-O member must now have LC_BUILD_VERSION platform 2 (iOS).
        ${otool} -l $a | awk -v a=$a '
          function done() { if (m != "") { n++; if (!ok) { bad++; print "not iOS: " m } } }
          /^[^ ].*\(.*\):$/ { done(); m = $0; ok = 0; bv = 0; next }
          /cmd LC_BUILD_VERSION/ { bv = 1; next }
          /cmd / { bv = 0 }
          bv && $1 == "platform" && ($2 == "2" || $2 == "IOS") { ok = 1 }
          END { done(); print a ": " n " objects, " bad + 0 " not iOS"; exit (bad > 0 || n == 0) }'
        # ARMv8.1 atomics (LSE) and v8.3 RCPC loads, which an apple-a7
        # cannot run.
        n=$(${otool} -tv $a | grep -cE '\b(ldadd|ldclr|ldeor|ldset|ldsmax|ldsmin|ldumax|ldumin|swp|casp?|ldapu?r)(a|l|al)?(b|h)?\b' || true)
        echo "$a: $n instructions newer than apple-a7"
        lse=$((lse + n))
      done
    '' + (if a12Only then ''
      echo "warning: ${compiler-nix-name} does not build for apple-a7 ($lse newer instructions)"
    '' else ''
      [ $lse = 0 ] || { echo "$lse instructions newer than apple-a7: older iPhones cannot run them" >&2; exit 1; }
    '') + ''
      mkdir -p $out/nix-support
      (cd confluence-ios && zip -r9 $out/confluence-ios.zip .)
      echo "file binary-dist $out/confluence-ios.zip" > $out/nix-support/hydra-build-products
    '';
  };

  # An app links libconfluence.a much as the driver does, and the App Store
  # build strips it, so the stripped driver stands in for the app's code.
  ios-sizes = sizeReport "ios-sizes" [
    { order = 70; platform = "iOS arm64";
      artifact = "`libconfluence.a` linked into an executable (the C driver)";
      files = "${buildPackages.runCommand "confluence-ios-driver-stripped" {} ''
        ${llvmStrip} --strip-all ${driver}/bin/driver -o $out
      ''}"; }
  ];
}

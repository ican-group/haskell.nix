# Jobs for the android targets (aarch64- and armv7a-android):
#
#   * libconfluence.so, the JNI library for hosts/android: the `confluence:jni`
#     sublibrary (platform/android/jni) and everything it depends on,
#     including the RTS, linked into one shared object;
#   * check-so, which inspects it with readelf (nothing in CI can load a
#     bionic .so: the exes only run under qemu because they are static);
#   * run-facts, the Platform facts of the static self-test exe under qemu;
#   * dist, a zip of the .so, the static exes and the Kotlin host sources.
#
# Cabal refuses `foreign-library` on Android, so the .so is linked by hand:
# `ghc -shared -flink-rts` with `-package-id` of the jni unit, from a package
# db that has it.  v1 components install their own db, and the component's
# `env` ghc already sees its dependencies.  A v2 slice prunes the composed
# store its dependencies were in once it is built, so the link has to run
# inside the slice's build, while that store is still there.
{ stdenv, lib, haskellLib, pkgsBuildBuild, project, llvmStrip, sizeReport, ... }:

let
  inherit (stdenv) hostPlatform;
  abi = if hostPlatform.isAarch64 then "arm64-v8a" else "armeabi-v7a";

  components = project.hsPkgs.confluence.components;
  jni = components.sublibs.jni;
  isV2 = jni.passthru.isSlice or false;

  # What the JVM looks up in libconfluence.so (Exports.hs, onload.c).
  exportedSymbols = [ "JNI_OnLoad" ]
    ++ map (m: "Java_org_haskell_confluence_Native_${m}") [ "new" "tap" "tick" "render" ];

  # The only libraries an app process can be assumed to have.  Anything else
  # (libffi, libgmp, libiconv, libc++_shared) has to be linked in statically.
  allowedNeeded = [ "libc.so" "libdl.so" "libm.so" "liblog.so" "libjnigraphics.so" ];

  # `link <ghc> <out dir> <package db>...`: link libconfluence.so from the
  # jni unit found in one of the dbs.
  linkFunction = ''
    link_libconfluence() {
      local ghc=$1 outDir=$2 db conf uid=""
      shift 2
      local dbArgs=()
      for db in "$@"; do
        [ -d "$db" ] || continue
        dbArgs+=(-package-db "$db")
        for conf in "$db"/*.conf; do
          [ -e "$conf" ] || continue
          if grep -q '^package-name: *confluence$' "$conf" \
             && grep -q '^lib-name: *jni$' "$conf"; then
            # ghc-pkg puts a long value on the next line, indented.
            uid=$(awk '/^id:/ { v = $0; sub(/^id:[ \t]*/, "", v)
                                if (v == "") { getline; v = $0 }
                                gsub(/[ \t]/, "", v); print v; exit }' "$conf")
          fi
        done
      done
      if [ -z "$uid" ]; then
        echo "link_libconfluence: no confluence:jni unit in $*" >&2
        exit 1
      fi
      echo "linking libconfluence.so from $uid"
      mkdir -p "$outDir/tmp"
      # GHC only links when it is given a module.  It must not import the
      # Prelude, which on a cross compiler would need the build machine's.
      printf '{-# LANGUAGE NoImplicitPrelude #-}\nmodule Bundle () where\n' \
        > "$outDir/tmp/Bundle.hs"
      # Export only what the JVM looks up.  Otherwise every symbol of the RTS
      # and base is exported too (a 2 MB dynamic string table), and could
      # interpose on, or be interposed by, another library in the process.
      printf '{\n  global:\n%s  local: *;\n};\n' \
        "$(printf '    %s;\n' ${toString exportedSymbols})" \
        > "$outDir/tmp/exports.map"
      # Nothing in the library references the JNI entry points, so ask the
      # linker for them (`-u`), or it would leave their archive members out.
      # `-z defs` makes a symbol nothing provides a link error rather than a
      # failure when the app loads the library.
      "$ghc" -v0 -shared -threaded -flink-rts -no-hs-main \
        -hide-all-packages "''${dbArgs[@]}" -package-id "$uid" \
        -outputdir "$outDir/tmp" \
        ${lib.concatMapStringsSep " " (s: "-optl-Wl,-u,${s}") exportedSymbols} \
        -optl-Wl,--version-script="$outDir/tmp/exports.map" \
        -optl-Wl,-soname,libconfluence.so -optl-Wl,-z,defs \
        "$outDir/tmp/Bundle.hs" -o "$outDir/libconfluence.so"
      rm -rf "$outDir/tmp"
    }
  '';

  linked =
    if isV2
      then
        # Appended to the slice's buildPhase, after cabal has built (and
        # registered) the jni unit and while the composed store still holds
        # all of its dependencies.  `discoverStore` (build-cabal-slice.nix)
        # sets `$ghcDir/$storePkgDb` to that store's package db.
        let ghc = builtins.head jni.nativeBuildInputs;
        in jni.overrideAttrs (old: {
          name = "confluence-android-so-slice";
          buildPhase = old.buildPhase + linkFunction + ''
            discoverStore
            link_libconfluence ${ghc}/bin/${ghc.targetPrefix or ""}ghc \
              "$buildRoot/android-so" "$ghcDir/$storePkgDb" \
              "$distDir"/packagedb/*
          '';
          installPhase = old.installPhase + ''
            mkdir -p $out/android-so
            cp "$buildRoot/android-so/libconfluence.so" $out/android-so/
          '';
        })
      else
        # `jni.env` is the component's ghc, whose global db is the jni
        # component's dependencies; the component's own db adds jni itself.
        stdenv.mkDerivation {
          name = "confluence-android-so-link";
          nativeBuildInputs = [ jni.env ];
          buildCommand = linkFunction + ''
            link_libconfluence ${jni.env}/bin/${project.pkg-set.config.ghc.package.targetPrefix or ""}ghc \
              $out/android-so ${jni}/package.conf.d
          '';
          meta.platforms = lib.platforms.all;
        };

  libconfluence = stdenv.mkDerivation {
    name = "libconfluence-${abi}";
    buildCommand = ''
      mkdir -p $out/lib/${abi}
      # --strip-unneeded keeps the dynamic symbol table (check-so checks the
      # stripped library).
      ${llvmStrip} --strip-unneeded ${linked}/android-so/libconfluence.so \
        -o $out/lib/${abi}/libconfluence.so
    '';
    meta.platforms = lib.platforms.all;
  };

  so = "${libconfluence}/lib/${abi}/libconfluence.so";

  selftest = components.exes.confluence-selftest;
  exe = components.exes.confluence;

  # The static exes, stripped, as the zip ships them (run-facts runs the
  # self-test from here).
  strippedExes = pkgsBuildBuild.runCommand "confluence-android-${abi}-exes" {} ''
    mkdir -p $out/bin
    ${llvmStrip} --strip-all ${selftest.exePath} -o $out/bin/confluence-selftest
    ${llvmStrip} --strip-all ${exe.exePath} -o $out/bin/confluence
  '';

in lib.optionalAttrs hostPlatform.isAndroid {
  inherit libconfluence;
  build-jni = jni;

  # Exports, no text relocations (Android refuses to load a library with
  # them, since API 23), and no NEEDED library a device doesn't have.
  check-so = stdenv.mkDerivation {
    name = "confluence-android-so-check";
    buildCommand = ''
      readelf=${stdenv.cc.bintools.targetPrefix}readelf
      $readelf -h ${so} | grep -E 'Class|Machine'
      $readelf -d -W ${so} > dynamic
      cat dynamic

      $readelf --dyn-syms -W ${so} > dynsyms
      for s in ${toString exportedSymbols}; do
        if ! awk -v s="$s" '$8 == s && $4 == "FUNC" && $5 == "GLOBAL" && $7 != "UND" { found = 1 } END { exit !found }' dynsyms; then
          echo "libconfluence.so does not export $s:" >&2
          grep -F "$s" dynsyms >&2 || true
          exit 1
        fi
        echo "exports $s"
      done
      # ...and nothing else (the version script hides the RTS and base).
      awk '$7 != "UND" && ($5 == "GLOBAL" || $5 == "WEAK") && $8 != "" { print $8 }' dynsyms \
        | sed 's/@.*//' | sort -u > defined
      printf '%s\n' ${toString exportedSymbols} | sort -u > expected-exports
      if ! diff -u expected-exports defined; then
        echo "libconfluence.so exports more than the JNI entry points" >&2
        exit 1
      fi

      if grep -q TEXTREL dynamic; then
        echo "libconfluence.so has text relocations" >&2
        exit 1
      fi

      sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' dynamic > needed
      echo "NEEDED: $(tr '\n' ' ' < needed)"
      for n in $(cat needed); do
        case " ${toString allowedNeeded} " in
          *" $n "*) ;;
          *) echo "libconfluence.so needs $n, which an Android device does not provide" >&2
             exit 1 ;;
        esac
      done
      touch $out
    '';
    meta.platforms = lib.platforms.all;
  };

  # The static self-test exe's Platform facts (stderr) under qemu.  There is
  # no property area or logd there, so the properties are unset and logcat
  # is not reachable, but the libc calls must work.
  run-facts = stdenv.mkDerivation (haskellLib.emulatorRunAttrs // {
    name = "confluence-android-facts";
    buildCommand = ''
      ${toString (selftest.config.testWrapper or [])} ${strippedExes}/bin/confluence-selftest \
        > stdout 2> stderr
      cat stderr
      for key in 'platform: android' \
                 '  ro.product.model: ' \
                 '  clock_gettime MONOTONIC: [0-9]*\.[0-9]* s' \
                 '  getrandom: 0x[0-9a-f]' \
                 '  __android_log_write: unavailable'; do
        grep -q "^$key" stderr || { echo "missing: $key" >&2; exit 1; }
      done
      touch $out
    '';
    meta.platforms = lib.platforms.all;
  });

  # Everything for a device: the JNI library in the layout an app's
  # `jniLibs` wants, the static exes for `adb shell`, and the Kotlin host.
  dist = stdenv.mkDerivation {
    name = "confluence-android-${abi}";
    nativeBuildInputs = [ pkgsBuildBuild.zip ];
    buildCommand = ''
      d=confluence-android-${abi}
      mkdir -p $d/jniLibs/${abi} $d/bin $out/nix-support
      cp ${so} $d/jniLibs/${abi}/
      cp ${strippedExes}/bin/* $d/bin/
      cp -r ${../hosts/android} $d/host
      chmod -R u+w $d
      mv $d/host/README.md $d/README.md
      zip -r $out/$d.zip $d
      echo "file binary-dist $out/$d.zip" > $out/nix-support/hydra-build-products
    '';
    meta.platforms = lib.platforms.all;
  };

  android-sizes = sizeReport "android-sizes" [
    { order = if hostPlatform.isAarch64 then 60 else 62; platform = "Android ${abi}";
      artifact = "`libconfluence.so` (JNI library for the app)"; files = so; }
    { order = if hostPlatform.isAarch64 then 61 else 63; platform = "Android ${abi}";
      artifact = "`confluence` (static terminal exe, for `adb shell`)";
      files = "${strippedExes}/bin/confluence"; }
  ];
}

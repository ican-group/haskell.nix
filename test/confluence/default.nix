# Confluence: a small tap-only game built for every target CI has (native,
# musl, windows, ghcjs, wasm, android) plus iOS (from the native aarch64-darwin
# compiler).  The per-target code is picked by `hs-source-dirs` conditionals in
# confluence.cabal; the per-target jobs live in ./nix/*.nix.
{ stdenv, lib, haskellLib, cabalProject', testSrc, compiler-nix-name, evalPackages
, evalSystem, testCabalProjectLocal, testInputMap, buildPackages, pkgsBuildBuild }:

let
  project = cabalProject' {
    inherit compiler-nix-name evalSystem;
    # Only what the package builds from.  Not the README (its size table is
    # generated from these jobs, see update-sizes.sh) or the files that
    # generate it, so updating the table rebuilds nothing; not the host apps,
    # web page or job files either, which the jobs take by path.
    src = haskellLib.cleanSourceWith {
      src = testSrc "confluence";
      filter = path: _type:
        !(builtins.elem (baseNameOf path)
            [ "README.md" "sizes.nix" "update-sizes.sh" "hosts" "nix" "web" ]
          && baseNameOf (dirOf path) == "confluence");
    };
    inputMap = testInputMap;
    # The Android GHCs report the target OS as plain `linux`, so
    # confluence.cabal selects its Android code with a flag.
    cabalProjectLocal = testCabalProjectLocal
      + lib.optionalString stdenv.hostPlatform.isAndroid ''
        package confluence
          flags: +android
      '';
  };

  args = {
    inherit stdenv lib haskellLib buildPackages pkgsBuildBuild project
      compiler-nix-name evalSystem testSrc testInputMap testCabalProjectLocal
      cabalProject';
    # Every confluence-selftest must print exactly this (after `\r` is
    # stripped): the shared core is identical on every target.
    expected = ./expected-selftest.txt;
    # Strips ELF, Mach-O, PE and wasm alike.  Nothing haskell.nix builds is
    # stripped (`dontStrip` defaults to true, and v2 slices never strip), so
    # the jobs that package an artifact strip it.
    llvmStrip = "${pkgsBuildBuild.llvmPackages.llvm}/bin/llvm-strip";
    # `sizeReport name rows`: a job measuring what a target ships, for the
    # table in README.md (sizes.nix).  Each row is
    # `{ order; platform; artifact; files; }`, where `files` (a shell word
    # list) are summed: bytes, and gzip -6 bytes (a typical web server
    # setting, close to a zip's deflate).
    sizeReport = name: rows: pkgsBuildBuild.runCommand "confluence-${name}" {} (''
      mkdir $out
      shopt -s nullglob
      row() { # order platform artifact files...
        local order=$1 platform=$2 artifact=$3 bytes=0 gz=0 f
        shift 3
        for f in "$@"; do
          bytes=$((bytes + $(wc -c < "$f")))
          gz=$((gz + $(gzip -6c "$f" | wc -c)))
        done
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
          "${compiler-nix-name}" "$order" "$platform" "$artifact" $bytes $gz \
          | tee -a $out/sizes.tsv
      }
    '' + lib.concatMapStrings (r: ''
      row ${toString r.order} ${lib.escapeShellArg r.platform} ${lib.escapeShellArg r.artifact} ${r.files}
    '') rows);
  };
in lib.recurseIntoAttrs (
  { ifdInputs = { inherit (project) plan-nix; }; }
  // import ./nix/common.nix args
  // import ./nix/posix.nix args
  // import ./nix/windows.nix args
  // import ./nix/web.nix args
  // import ./nix/android.nix args
  // import ./nix/ios.nix args)

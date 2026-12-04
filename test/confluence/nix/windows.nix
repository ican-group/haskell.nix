# Jobs for the windows targets (mingwW64, ucrt64): the GDI `confluence.exe`,
# a zip of it with the DLLs it needs, and runs of the zipped exe under wine.
{ stdenv, lib, haskellLib, pkgsBuildBuild, project, expected, llvmStrip, sizeReport, ... }:

let
  exe = project.hsPkgs.confluence.components.exes.confluence;

  # The wine wrapper (`overlays/mingw_w64.nix`).  v1 components and v2 slices
  # both carry the component config, which is where the windows module sets it
  # (`lib/check.nix` finds it the same way).
  testWrapper = toString (exe.config.testWrapper or []);

  # Where the non-system DLLs the exe imports can come from: what the
  # component was linked against (v2 slices list it as `runtimeLibs`) plus the
  # GHC runtime's own dependencies.
  dllSources = map lib.getLib (
    (exe.passthru.runtimeLibs or [])
    ++ (with project.pkgs; [ gmp libffi windows.mingw_w64_pthreads ]));

  # The exe and every DLL it needs that Windows doesn't provide.  The runs
  # below use this directory (and nothing else on wine's `Path`), so they also
  # check that it is complete.
  dist = stdenv.mkDerivation {
    name = "confluence-windows-dist";
    nativeBuildInputs = [ pkgsBuildBuild.zip ];
    buildCommand = ''
      mkdir -p confluence $out/nix-support
      # Stripped: the wine runs below use this copy, so they check it.
      ${llvmStrip} --strip-all ${exe}/bin/confluence.exe -o confluence/confluence.exe
      chmod -R u+w confluence

      # Copy each imported DLL found in a `dllSources` directory, then the
      # DLLs that it imports in turn.  Anything not found is a system DLL.
      todo=confluence/confluence.exe
      while [ -n "$todo" ]; do
        next=
        for f in $todo; do
          for dll in $(${stdenv.cc.targetPrefix}objdump -p "$f" | sed -n 's/^\s*DLL Name: //p'); do
            [ -e "confluence/$dll" ] && continue
            for dir in ${lib.concatMapStringsSep " " (d: "${d}/bin") dllSources}; do
              if [ -e "$dir/$dll" ]; then
                echo "bundling $dll from $dir"
                cp "$dir/$dll" confluence/
                chmod u+w "confluence/$dll"
                next="$next confluence/$dll"
                break
              fi
            done
          done
        done
        todo=$next
      done

      cat > confluence/README.txt <<'EOF'
      Confluence: a tap-only puzzle about wave fronts meeting.

      Double-click confluence.exe (or run it from a console, where it also
      prints what it learnt from GetNativeSystemInfo, RtlGetVersion,
      QueryPerformanceCounter and BCryptGenRandom).  Click or touch the board
      to place drops; click a drop again to change its delay; click Release
      to send out the waves.  Bloom every seed to clear the level.

        confluence.exe [level]        start at a given level
        confluence.exe --facts        print the platform facts
        confluence.exe --gdi-selftest render level 1 through GDI and print
                                      its checksum
      EOF
      sed -i 's/$/\r/' confluence/README.txt

      cp -r confluence $out/
      zip -r $out/confluence-${stdenv.hostPlatform.config}.zip confluence
      echo "file binary-dist $out/confluence-${stdenv.hostPlatform.config}.zip" \
        > $out/nix-support/hydra-build-products
    '';
    meta.platforms = lib.platforms.all;
  };

  # Run the zipped exe under wine with `args`, saving stdout (without `\r`).
  run = name: args: stdenv.mkDerivation (haskellLib.emulatorRunAttrs // {
    name = "confluence-${name}";
    buildCommand = ''
      mkdir -p $out
      ${testWrapper} ${dist}/confluence/confluence.exe ${args} > stdout
      tr -d '\r' < stdout > $out/stdout
      cat $out/stdout
    '';
    meta.platforms = lib.platforms.all;
  });

in lib.optionalAttrs stdenv.hostPlatform.isWindows {
  build-exe = exe;
  inherit dist;

  # Level 1 drawn into a GDI DIB section, blitted to a second memory DC and
  # read back with GetDIBits must match the shared renderer's RGBA checksum.
  run-gdi-selftest = stdenv.mkDerivation {
    name = "confluence-gdi-selftest-check";
    buildCommand = ''
      grep '^level 1 start ' ${expected} > expected
      diff -u expected ${run "gdi-selftest" "--gdi-selftest"}/stdout
      touch $out
    '';
    meta.platforms = lib.platforms.all;
  };

  run-facts = stdenv.mkDerivation {
    name = "confluence-facts-check";
    buildCommand = ''
      facts=${run "facts" "--facts"}/stdout
      for key in 'GetNativeSystemInfo architecture: x64' \
                 'GetNativeSystemInfo processors: ' \
                 'RtlGetVersion: [0-9]*\.[0-9]*\.[0-9]' \
                 'QueryPerformanceFrequency: [1-9]'; do
        grep -q "^  $key" $facts || { echo "missing: $key"; cat $facts; exit 1; }
      done
      touch $out
    '';
    meta.platforms = lib.platforms.all;
  };

  windows-sizes = sizeReport "windows-sizes" [
    { order = 50; platform = "Windows x86_64 (${stdenv.hostPlatform.libc})";
      artifact = "`confluence.exe` (GDI window) and the DLLs it needs";
      files = "${dist}/confluence/*.exe ${dist}/confluence/*.dll"; }
  ];
}

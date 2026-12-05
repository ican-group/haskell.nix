# Jobs for the posix terminal targets: Linux (native and musl) and macOS
# (native, not iOS).  Android also uses the posix frontend, but its jobs live
# in ./android.nix.
{ stdenv, lib, haskellLib, project, pkgsBuildBuild, llvmStrip, sizeReport, ... }:

let
  hp = stdenv.hostPlatform;
  enabled = (hp.isLinux && !hp.isAndroid) || (hp.isDarwin && !hp.isiOS);

  exe = project.hsPkgs.confluence.components.exes.confluence;

  meta.platforms = lib.platforms.all;

  # What the zip ships; posix-run-facts runs this one, so it also checks that
  # stripping (which on macOS has to keep the ad-hoc code signature valid)
  # leaves a working exe.
  stripped = pkgsBuildBuild.runCommand "confluence-${hp.config}-stripped" {} ''
    mkdir -p $out/bin
    ${llvmStrip} --strip-all ${exe.exePath} -o $out/bin/confluence
  '';

  platformName =
    if hp.isDarwin then "macOS ${if hp.isAarch64 then "arm64" else hp.parsed.cpu.name}"
    else "Linux ${if hp.isMusl then "musl" else "glibc"} ${hp.parsed.cpu.name}"
      + lib.optionalString hp.isMusl " (static)";
in lib.optionalAttrs enabled {
  posix-build = exe;

  # `confluence --facts` makes the low-level calls (uname, sysinfo,
  # getrandom, clock_gettime on Linux; sysctlbyname, mach_absolute_time,
  # getentropy on macOS) and prints the results.
  posix-run-facts = stdenv.mkDerivation (haskellLib.emulatorRunAttrs // {
    name = "confluence-facts";
    buildCommand = ''
      exe=${stripped}/bin/confluence
      ${toString exe.config.testWrapper} $exe --facts > facts.txt
      cat facts.txt
      grep -q '^platform: ' facts.txt
      [ "$(wc -l < facts.txt)" -gt 3 ]
    '' + lib.optionalString hp.isMusl ''
      printf "checking that the executable is statically linked... " >&2
      (${haskellLib.lddForTests} $exe 2>&1 || true) | grep -i "not a"
    '' + ''
      mkdir $out
      cp facts.txt $out/
    '';
    inherit meta;
  });

  # A zip of the exe for Hydra's download link.  The musl one is static and
  # runs on any x86_64 Linux; the others need the Nix store they were built
  # against.
  posix-zip = stdenv.mkDerivation {
    name = "confluence-${hp.config}-zip";
    nativeBuildInputs = [ pkgsBuildBuild.zip ];
    # Nix strips the common indent, so the README lines start at column 0.
    buildCommand = ''
      mkdir -p confluence $out/nix-support
      cp ${stripped}/bin/confluence confluence/confluence
      chmod u+w confluence/confluence
      cat > confluence/README.txt <<'EOF'
      Confluence (${hp.config})

      A tap-only puzzle about wave fronts meeting, in the terminal.

        ./confluence              a random level
        ./confluence --level N    start at level N
        ./confluence --facts      print what the low-level platform calls return

      Play with the mouse in a terminal that supports xterm SGR mouse reporting
      (most do).  Click empty cells to place drops; click a drop again to change
      its delay (0, 1, 2, 3, then removed).  Click Release to send the waves.
      A seed blooms when two or more fronts reach it on the same step; bloom
      every seed to clear the level.  [QUIT] or Ctrl-C leaves.
      EOF
      zip -r $out/confluence-${hp.config}.zip confluence
      echo "file binary-dist $out/confluence-${hp.config}.zip" > $out/nix-support/hydra-build-products
    '';
    inherit meta;
  };

  posix-sizes = sizeReport "posix-sizes" [
    { order = if hp.isDarwin then 40 else if hp.isMusl then 31 else 30;
      platform = platformName; artifact = "`confluence` (terminal UI)";
      files = "${stripped}/bin/confluence"; }
  ];
}

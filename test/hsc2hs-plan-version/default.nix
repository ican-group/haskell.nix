# The v1 builder runs the hsc2hs the plan chose for a package that asks for
# it as a build tool (#1772), as cabal v2-build does, rather than always the
# compiler's.  The package's constraint rules out the patched hsc2hs
# haskell.nix offers every plan (see test/hsc2hs-patched), so the plan's is a
# Hackage release.
#
#   * `plan` checks the plan chose one hsc2hs, and not the patched one (at
#     eval time, from plan.json).
#   * `builder` checks the component is configured with the hsc2hs among its
#     build tools (`--with-hsc2hs`), and that it is the version the plan
#     chose.
#   * `run` builds and runs a program whose constants come from a .hsc file.
{ stdenv, lib, project', haskellLib, testSrc, compiler-nix-name, evalPackages, evalSystem
, buildPackages, testCabalProjectLocal, testInputMap }:

let
  project = project' {
    inherit compiler-nix-name evalSystem;
    src = testSrc "hsc2hs-plan-version";
    inputMap = testInputMap;
    cabalProjectLocal = testCabalProjectLocal;
  };

  patched = buildPackages.haskell-nix.hsc2hs-patched-version;

  # The context has to go: `repo.uri` names the patched hsc2hs repository's
  # store path.
  planJson = builtins.fromJSON (builtins.unsafeDiscardStringContext
    (builtins.readFile (project.plan-nix + "/plan.json")));
  byId = lib.listToAttrs (map (p: { name = p.id; value = p; }) planJson.install-plan);
  # The hsc2hs versions this test's own package builds with (its
  # `exe-depends`).
  hsc2hsVersions = lib.unique (lib.concatMap (p:
      map (d: byId.${d}.pkg-version)
        (lib.filter (d: byId.${d}.pkg-name or "" == "hsc2hs") (p.exe-depends or [])))
    (lib.filter (p: p.pkg-name or "" == "hsc2hs-plan-version") planJson.install-plan));
  # (`plan` reports a plan without exactly one.)
  wanted = if hsc2hsVersions == [] then "none" else builtins.head hsc2hsVersions;

  exe = project.hsPkgs.hsc2hs-plan-version.components.exes.hsc2hs-plan-version;
  # The hsc2hs among the component's build tools (the package or its exe
  # component).  `builder` checks it is the one the component is configured
  # with, and that it is the version the plan chose.
  hsc2hsTool = lib.findFirst (x: x != null && x.identifier.name or "" == "hsc2hs")
    (throw "hsc2hs-plan-version: no hsc2hs among the build tools")
    exe.config.build-tools;
  hsc2hs = if hsc2hsTool.isHaskell or false
    then hsc2hsTool.components.exes.hsc2hs
    else hsc2hsTool;

in lib.recurseIntoAttrs {
  # The v1 builder is what this is about, and the stable-haskell compilers
  # only work with the v2 builder.
  meta.disabled =
    buildPackages.haskell-nix.compiler.${compiler-nix-name}.isStableHaskell or false;

  ifdInputs = {
    inherit (project) plan-nix;
  };

  plan = stdenv.mkDerivation {
    name = "hsc2hs-plan-version-plan";
    buildCommand =
      if builtins.length hsc2hsVersions == 1 && wanted != patched
        then "touch $out"
        else ''
          echo "expected the plan to use one hsc2hs other than ${patched}, it has: ${toString hsc2hsVersions}" >&2
          exit 1
        '';
    meta.platforms = lib.platforms.all;
  };

  builder = stdenv.mkDerivation {
    name = "hsc2hs-plan-version-builder";
    buildCommand =
      # Without the string context: `hasInfix` makes a regex of it.
      if !lib.hasInfix
            (builtins.unsafeDiscardStringContext "--with-hsc2hs=${hsc2hs}/bin/hsc2hs")
            (builtins.unsafeDiscardStringContext exe.configurePhase)
        then ''
          echo "expected the component to be configured with --with-hsc2hs=${hsc2hs}/bin/hsc2hs" >&2
          exit 1
        ''
        else ''
          ${hsc2hs}/bin/hsc2hs --version | tee version
          grep -q "^hsc2hs version ${lib.escapeRegex wanted}$" version
          touch $out
        '';
    meta.platforms = lib.platforms.all;
  };

  run = stdenv.mkDerivation {
    name = "hsc2hs-plan-version-run";
    buildCommand = ''
      cat ${haskellLib.check exe}/test-stdout
      grep -q 'hsc2hs constants ok' ${haskellLib.check exe}/test-stdout
      touch $out
    '';
    meta.platforms = lib.platforms.all;
    passthru = { inherit project; };
  };
}

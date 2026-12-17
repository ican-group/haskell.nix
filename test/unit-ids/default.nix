# Builds of a library that differ must have different unit ids (#2731).  The
# id is in the library's symbols and in its shared library's name (its
# soname), so when one process loads two builds with the same id, the second
# is taken for the first.  HLS does that: it runs a project's Template Haskell
# in its own process, where its own dependencies are loaded already, and
# fails with "undefined symbol" when the project's build of one of them
# exports more than HLS's.
#
# Each variant below is another build of `unit-ids-dep`.  `host` stands in for
# HLS: it is linked dynamically to the `plain` one and loads the shared
# library of `unit-ids-consumer`, built against the `unfoldings` one with a
# specialisation that uses a symbol only that build exports.
{ stdenv, lib, project', haskellLib, testSrc, compiler-nix-name, evalPackages, evalSystem, buildPackages
, testCabalProjectLocal, testInputMap }:

let
  # A stable-haskell compiler only works with the v2 builder (see the
  # `builderVersion` default in modules/cabal-project.nix).
  onlyV2 = buildPackages.haskell-nix.compiler.${compiler-nix-name}.isStableHaskell or false;

  mkProject = builderVersion: { cabalProjectLocal ? "", module ? {} }: (project' {
    inherit compiler-nix-name evalSystem;
    src = testSrc "unit-ids";
    inputMap = testInputMap;
    cabalProjectLocal = testCabalProjectLocal + cabalProjectLocal;
    modules = [
      module
      # On macOS the v1 builder leaves the rpath of dynamically linked
      # executables and libraries pointing at the directory its config files
      # were in during the build.  This keeps that directory.
      { keepConfigFiles = true; }
    ];
  }).appendModule { inherit builderVersion; };

  variants = {
    plain = {};
    unfoldings.cabalProjectLocal = ''
      package unit-ids-dep
        ghc-options: -fexpose-all-unfoldings
    '';
    module-option.module.packages.unit-ids-dep.ghcOptions = [ "-fno-full-laziness" ];
    patched.module.packages.unit-ids-dep.patches = [ ./dep.patch ];
  };

  mkCase = builderVersion:
    let
      projects = lib.mapAttrs (_: mkProject builderVersion) variants;
      depOf = project: project.hsPkgs.unit-ids-dep.components.library;
      deps = lib.mapAttrs (_: depOf) projects;
      host = projects.plain.hsPkgs.unit-ids-host.components.exes.unit-ids-host;
      consumer = projects.unfoldings.hsPkgs.unit-ids-consumer.components.library;
    in stdenv.mkDerivation {
      name = "unit-ids-v${toString builderVersion}-test";

      buildCommand = ''
        # `sharedLib <library> <package>` finds the package's shared library.
        sharedLib() {
          find -L "$1" -name "libHS$2-*-ghc*${stdenv.hostPlatform.extensions.sharedLibrary}" -print -quit | grep .
        }

        printf "checking that different builds have different ids...\n" >& 2
        touch ids
        ${lib.concatStrings (lib.mapAttrsToList (name: dep: ''
          so=$(sharedLib ${dep} unit-ids-dep)
          echo "$(basename "$so") ${name}" >> ids
        '') deps)}
        cat ids >& 2
        duplicates=$(cut -d ' ' -f 1 ids | sort | uniq -d)
        if [ -n "$duplicates" ]; then
          echo "FAIL: used for more than one build: $duplicates" >& 2
          failed=1
        fi

        ${# The profiled variant has to be the same unit as the plain one: a
          # component can get one directly and the other through a dependency.
          lib.optionalString (builderVersion == 1
            && deps.plain.unitIdHash != deps.plain.profiled.unitIdHash) ''
          echo "FAIL: the profiled variant has an id of its own" >& 2
          failed=1
        ''}
        printf "checking that a process using one build can load another...\n" >& 2
        ${# The v2 builder drops a dynamically linked executable's rpath to its
          # dependencies' slices, so say where the `plain` library is.
          lib.optionalString (builderVersion == 2) ''
          export ${if stdenv.hostPlatform.isDarwin then "DYLD_LIBRARY_PATH" else "LD_LIBRARY_PATH"}=$(dirname "$(sharedLib ${deps.plain} unit-ids-dep)")
        ''}
        if ! ${host}/bin/unit-ids-host "$(sharedLib ${consumer} unit-ids-consumer)" >& 2; then
          echo "FAIL: could not load the library" >& 2
          failed=1
        fi

        [ -z "''${failed:-}" ]
        touch $out
      '';

      meta.platforms = lib.platforms.unix;
      passthru = { inherit projects deps host consumer; };
    };

in lib.recurseIntoAttrs ({
  # Needs shared libraries, and runs a program linked to them.
  meta.disabled = haskellLib.isCrossHost || stdenv.hostPlatform.isMusl;
  # The other variants only differ in modules, which are not part of the plan.
  ifdInputs = lib.listToAttrs (lib.concatMap (builderVersion:
    map (name: lib.nameValuePair "${name}-v${toString builderVersion}"
      (mkProject builderVersion variants.${name}).plan-nix) [ "plain" "unfoldings" ])
    ([ 2 ] ++ lib.optional (!onlyV2) 1));
  run-v2 = mkCase 2;
} // lib.optionalAttrs (!onlyV2) {
  run-v1 = mkCase 1;
})

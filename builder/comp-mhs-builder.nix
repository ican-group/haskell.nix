# Builds a single component of a package with MicroHs
# (`compiler-nix-name = "mhs"`), the way comp-builder.nix does with GHC: the
# package's Setup (nix-tools' `default-setup`, linked with the stable-haskell
# Cabal fork, which knows MicroHs) configures, builds, copies and registers
# the component, against a package database of its dependencies.
#
# MicroHs has no `ghc-pkg`: a package database is a directory of `.conf`
# registration files, with the libraries that come with mhs in its own
# database, which Cabal finds through `mhs --info` (`--package-db=global`).
# A library installs its `.pkg` file (and C sources) under `$out/lib` and its
# registration in `$out/package.conf.d`; a component's database links the
# registrations of the libraries it depends on, directly or not (library
# outputs propagate their library dependencies).
#
# What GHC has and mhs does not is left out: profiling, shared libraries,
# haddock, hie files, coverage, the GHC environment and wrappers.
{ pkgs, stdenv, buildPackages, lib, haskellLib, ghc }:
{ componentId
, component
, package
, name # This is the package name
, setup
, src
, flags
, cabalFile
, cabal-generator
, patches ? []
, preUnpack ? component.preUnpack, postUnpack ? component.postUnpack
, configureFlags ? component.configureFlags
, prePatch ? component.prePatch, postPatch ? component.postPatch
, preConfigure ? component.preConfigure, postConfigure ? component.postConfigure
, setupBuildFlags ? component.setupBuildFlags
, preBuild ? component.preBuild , postBuild ? component.postBuild
, setupInstallFlags ? component.setupInstallFlags
, preInstall ? component.preInstall , postInstall ? component.postInstall
, build-tools ? component.build-tools
, pkgconfig ? component.pkgconfig
, platforms ? component.platforms
, dontStrip ? component.dontStrip
, prebuilt-depends ? []
, ...
}@drvArgs:

let
  mhs = ghc;

  resolvedPatches = map (p:
    if builtins.isFunction p
      then p { inherit (package.identifier) version; }
      else p
    ) patches;

  cleanSrc = haskellLib.rootAndSubDir (
    if cabal-generator == "hpack" && !(package.cleanHpack or false)
      then src
      else haskellLib.cleanCabalComponent package component
        "${componentId.ctype}-${componentId.cname}" src);

  nameOnly = "${package.identifier.name}-${componentId.ctype}-${componentId.cname}";
  fullName = "${nameOnly}-${package.identifier.version}";

  isLibrary = haskellLib.isLibrary componentId;
  isMainLibrary = isLibrary && componentId.cname == package.identifier.name;

  libDeps = haskellLib.uniqueWithName
    (map haskellLib.dependToLib component.depends ++ prebuilt-depends);

  resolvedBuildTools = map
    (p: if builtins.isFunction p
      then p { inherit (package.identifier) version; }
      else p) build-tools;
  executableToolDepends =
    (lib.concatMap (c: if c.isHaskell or false
      then builtins.attrValues (c.components.exes or {})
      else [c])
      (builtins.filter (x: x != null) resolvedBuildTools))
    ++ lib.optional (pkgconfig != []) buildPackages.cabalPkgConfigWrapperReal;

  # As comp-builder.nix's: what the unit id of a library changes with.
  unitIdHash = builtins.substring 0 22 (builtins.hashString "sha256" (builtins.toJSON {
    depends = map (d: d.unitIdHash or "${d}") libDeps;
    src = [ "${cleanSrc.root}" cleanSrc.subDir (package.identifier.unit-id or null) ];
    patches = map (p: "${p}") (lib.filter (p: p != null) (lib.flatten resolvedPatches));
    libs = map (p: "${p}") (lib.filter (p: p != null) (lib.flatten [ component.libs pkgconfig ]));
    compiler = "${mhs}";
    inherit flags cabalFile configureFlags setupBuildFlags
      preUnpack postUnpack prePatch postPatch preConfigure postConfigure
      preBuild postBuild preInstall postInstall;
  }));

  # The database of the libraries that come with mhs.
  mhsDb = "${mhs}/${mhs.pkgDbSubdir}";

  configureFlags' = [
      "--prefix=$out"
      (haskellLib.componentTarget componentId)
      "--mhs"
      "--with-compiler=${mhs}/bin/mhs"
      "--package-db=clear"
      "--package-db=global"
      "--package-db=$db"
      "--exact-configuration"
      "$(sort -u $TMPDIR/exact-deps)"
    ]
    ++ lib.mapAttrsToList (fname: val: "--flags=${lib.optionalString (!val) "-"}${fname}") flags
    ++ lib.optional (pkgconfig != [])
      "--with-pkg-config=${buildPackages.cabalPkgConfigWrapperReal.targetPrefix}pkg-config"
    ++ lib.optional isLibrary
      "--ipid=${package.identifier.name}-${package.identifier.version}-${unitIdHash}"
    ++ configureFlags;

  exeName = componentId.cname;
  testExecutable = "dist/build/${componentId.cname}/${exeName}";

  drv = stdenv.mkDerivation ({
    pname = nameOnly;
    inherit (package.identifier) version;
    src = cleanSrc.root;

    inherit cabalFile dontStrip;
    passAsFile = [ "cabalFile" ];

    SETUP_HS = setup + "/bin/${setup.exeName}";

    nativeBuildInputs = [ mhs ] ++ executableToolDepends;
    buildInputs = lib.optionals (!isLibrary) libDeps
      ++ lib.flatten component.libs
      ++ lib.concatLists pkgconfig;
    propagatedBuildInputs = lib.optionals isLibrary libDeps;

    prePatch =
      (lib.optionalString (cleanSrc.subDir != "") ''
        cd ${lib.removePrefix "/" cleanSrc.subDir}
      '') +
      (if cabalFile != null
        then ''cp -v $cabalFilePath ${package.identifier.name}.cabal''
        else lib.optionalString (cabal-generator == "hpack") ''
          ${buildPackages.haskell-nix.nix-tools-unchecked}/bin/hpack
        '') + lib.optionalString (prePatch != null) "\n${prePatch}";

    configurePhase = ''
      runHook preConfigure
      export HOME=$TMPDIR
      db=$TMPDIR/package.conf.d
      mkdir -p $db
      : > $TMPDIR/exact-deps
      # The libraries this one depends on that come with mhs.
      for p in ${lib.concatStringsSep " " (component.pre-existing or [])}; do
        conf=$(grep -lx "name: $p" ${mhsDb}/*.conf | head -1)
        if [ -z "$conf" ]; then
          echo "ERROR: $p is not in the package database of ${mhs.name}" >&2
          exit 1
        fi
        echo "--dependency=$p=$(sed -n 's/^id: *//p' $conf)" >> $TMPDIR/exact-deps
      done
      # The libraries built for it, and the ones they depend on.
      for p in "''${pkgsHostTarget[@]}"; do
        if [ -d $p/package.conf.d ]; then
          for conf in $p/package.conf.d/*.conf; do
            ln -sf $conf $db/
          done
        fi
        if [ -f $p/exactDep/configure-flags ]; then
          cat $p/exactDep/configure-flags >> $TMPDIR/exact-deps
        fi
      done
      echo Configure flags:
      printf "%q " ${lib.concatStringsSep " " configureFlags'}
      echo
      $SETUP_HS configure ${lib.concatStringsSep " " configureFlags'}
      runHook postConfigure
    '';

    buildPhase = ''
      runHook preBuild
      $SETUP_HS build ${haskellLib.componentTarget componentId} ${lib.concatStringsSep " " setupBuildFlags}
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
    '' + (if haskellLib.isTest componentId || haskellLib.isBenchmark componentId
      then ''
        # `Setup copy` does not install tests and benchmarks.
        mkdir -p $out/bin
        cp ${testExecutable} $out/bin/
      ''
      else ''
        $SETUP_HS copy ${lib.concatStringsSep " " setupInstallFlags}
      '') + lib.optionalString isLibrary ''
        $SETUP_HS register --gen-pkg-config=${fullName}.conf
        id=$(sed -n 's/^id: *//p' ${fullName}.conf)
        mkdir -p $out/package.conf.d $out/exactDep
        cp ${fullName}.conf $out/package.conf.d/$id.conf
        echo "--dependency=${
          if isMainLibrary
            then package.identifier.name
            else "${package.identifier.name}:${componentId.cname}"}=$id" > $out/exactDep/configure-flags
      '' + ''
      runHook postInstall
    '';

    passthru = {
      identifier = package.identifier // {
        component-id = "${package.identifier.name}:${componentId.ctype}:${componentId.cname}";
        component-name = componentId.cname;
        component-type = componentId.ctype;
      };
      config = component;
      srcSubDir = cleanSrc.subDir;
      srcSubDirPath = cleanSrc.root + cleanSrc.subDir;
      inherit exeName unitIdHash executableToolDepends;
      exePath = drv + "/bin/${exeName}";
      # lib/check.nix runs the tests of these as it does v2 slices'.
      isMhsComponent = true;
      coverageIgnored = false;
      coverageIgnoredMessage = "";
    };

    meta = {
      homepage = package.homepage or "";
      description = package.synopsis or "";
      license = haskellLib.cabalToNixpkgsLicense package.license;
      platforms = if platforms == null then lib.platforms.all else platforms;
    } // lib.optionalAttrs (haskellLib.isExecutableType componentId) {
      mainProgram = exeName;
    };
  }
  // lib.optionalAttrs (resolvedPatches != []) { patches = resolvedPatches; }
  // haskellLib.optionalHooks {
    inherit preUnpack postUnpack postPatch preConfigure postConfigure
      preBuild postBuild preInstall postInstall;
  });
in drv

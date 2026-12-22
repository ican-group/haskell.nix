# What lib/load-cabal-plan.nix reads for a plan.json made by a
# make-install-plan older than the one that writes each unit's package
# information (`build-type`, `extra-libraries`, ...): the Cabal2Nix files
# plan-to-nix wrote beside it.  Such plans are the `materialized` plan-nix
# directories (the boot alex, happy and hscolour GHC is built with: reading
# them this way keeps those compilers as they are) and solves by an older
# nix-tools.  Delete this file once neither is left.
{ pkgs, haskellLib, callProjectResults, localRootDir }:
let
  # We use unsafeDiscardStringContext to ensure that we don't query this derivation when importing
  # each package. The cost can be very high when using a remote store, as we need to do a network call.
  nixFilesDir = builtins.unsafeDiscardStringContext callProjectResults.projectNix.outPath + callProjectResults.src.origSubDir or "";
  isLocalUnit = p: p.type == "configured" && p.style == "local";
  # The Cabal2Nix file plan-to-nix wrote for a unit.
  fileOf = p:
    if isLocalUnit p then nixFilesDir + "/.plan.nix/${p.pkg-name}.nix"
    else if builtins.pathExists (nixFilesDir + "/cabal-files/${p.pkg-name}.nix")
      then nixFilesDir + "/cabal-files/${p.pkg-name}.nix"
    else if builtins.pathExists (nixFilesDir + "/.plan.nix/${p.pkg-name}.nix")
      then nixFilesDir + "/.plan.nix/${p.pkg-name}.nix"
    else null;
  # The pkg-config names a package's `.cabal` file declares under the plan's
  # flags: its Cabal2Nix term read with an empty map, so every name falls to
  # the handler, which returns it.
  pkgconfNamesOf = file: args: if file == null then [] else
    pkgs.lib.concatMap pkgs.lib.concatLists (pkgs.lib.catAttrs "pkgconfig"
      (haskellLib.getAllComponents (import file (args // {
        hsPkgs = {}; pkgconfPkgs = {};
        errorHandler = args.errorHandler // { pkgConfDepError = name: [ name ]; };
      }))));
  # The `build-depends` of every component a package's `.cabal` file
  # declares, planned or not, under the plan's flags.  Read like
  # `pkgconfNamesOf`: with an empty `hsPkgs` every dependency falls to
  # `buildDepError`, which returns its Cabal name (`dep`, or `pkg:sublib`).
  # Keyed by component id (`pkg:lib:pkg`, `pkg:test:t`, ...).
  componentDependNamesOf = name: file: args:
    let
      value = import file (args // {
        hsPkgs = {};
        errorHandler = args.errorHandler // { buildDepError = dep: dep; };
      });
      components = value.components or {};
      namesOf = c: pkgs.lib.filter builtins.isString (c.depends or []);
    in pkgs.lib.optionalAttrs ((components.library or null) != null) {
        "${name}:lib:${name}" = namesOf components.library;
      }
      // pkgs.lib.concatMapAttrs (collection: prefix:
          pkgs.lib.mapAttrs' (n: c: pkgs.lib.nameValuePair "${name}:${prefix}:${n}" (namesOf c))
            (components.${collection} or {}))
        haskellLib.componentPrefix;
in {
  # The unit's package information, as lib/load-cabal-plan.nix uses it.
  # `args` are the package's module args.
  info = p: args:
    let
      file = fileOf p;
      cabal2nix =
        if file != null then import file (args // { hsPkgs = {}; })
        else
          # TODO make this an error?
          __trace "WARNING no `.nix` file for ${p.pkg-name} in ${nixFilesDir}." {};
    in {
      package = (cabal2nix.package or {}) // {
        pkgconfNames = pkgconfNamesOf file args;
        setup-depends = []; # The correct setup depends will be in `components.setup.depends`
      };
      # The component's options, by plan component name (`lib`, `exe:x`).
      component = n:
        if n == "lib" then cabal2nix.components.library
        else let m = builtins.match "([a-z]+):(.*)" n;
                 collection = pkgs.lib.findFirst (c: haskellLib.componentPrefix.${c} == builtins.elemAt m 0)
                   null (builtins.attrNames haskellLib.componentPrefix);
             in cabal2nix.components.${collection}.${builtins.elemAt m 1};
      # Use the `.cabal` file from the `Cabal2Nix` if it for the matching
      # version of the package (the one in the plan).
      cabalFile =
        if cabal2nix ? package-description-override && p.pkg-version == cabal2nix.package.identifier.version
          then cabal2nix.package-description-override
          else null;
      cabal-generator =
        if p.pkg-src.type or "" == "local" then cabal2nix.cabal-generator or null else null;
      # The `.cabal` file the project's `hpack` generated for a local package.
      hpackCabalFile =
        if p.pkg-src.type or "" == "local"
          && (callProjectResults.hpackCabalFiles or {}) != {}
          && !pkgs.lib.hasPrefix "/" p.pkg-src.path
          && callProjectResults.hpackCabalFiles ? ${localRootDir p}
        then callProjectResults.hpackCabalFiles.${localRootDir p}.text
        else null;
      componentDependNames = componentDependNamesOf p.pkg-name file args;
    };
}

# Layered dev shells ("devx") for CI: a GHC, cabal, the common C libraries
# and, for `-iog` shells, the libraries and tools Cardano projects need.
# Each shell is published as an OCI artifact whose layers are shared with
# the other shells that use them, so a runner downloads a GHC once per
# compiler rather than once per shell (.github/workflows/devx.yml,
# .github/actions/devx).
#
# Shells are named `<compiler>[-static|-js][-tools][-iog]`:
#   -static  build fully static executables with musl (x86_64-linux);
#   -js      build with the GHC JavaScript backend;
#   -tools   with HLS (where it supports the compiler) and hlint;
#   -iog     with the IOG libraries and tools.
#
# The package sets are built the way ci.nix builds them (including its
# `musl64` and `ghcjs` cross targets), so the shells use the very GHC
# derivations Hydra already builds for CI, and their `.small` variant (no
# profiling libraries or docs) where the GHC has one.
{ haskellNix, system, evalSystem ? "x86_64-linux" }:
let
  inherit (haskellNix.inputs.nixpkgs) lib;
  config = import ./config.nix;
  nixpkgsArgs = import ../ci-nixpkgs-args.nix { inherit haskellNix lib; };
  importPkgs = args: import haskellNix.inputs.nixpkgs-unstable (nixpkgsArgs // { inherit system; } // args);
  pkgs = importPkgs {};
  # The same nixpkgs version's systems as ci.nix uses (they can differ
  # between nixpkgs versions).
  targetPkgs = {
    native = pkgs;
    static = importPkgs { crossSystem = pkgs.lib.systems.examples.musl64; };
    js = importPkgs { crossSystem = pkgs.lib.systems.examples.ghcjs; };
  };
  targets = config.targets.${system};
  compilers = config.compilersFor.${system} or config.compilers;
  suffix = target: lib.optionalString (target != "native") "-${target}";

  resolve = pkgs.haskell-nix.resolve-compiler-name;
  compilerFor = target: c: targetPkgs.${target}.buildPackages.haskell-nix.compiler.${resolve c};
  # A split hadrian GHC's `.small` is its build's `out` output (no second
  # build).  Others (stable-haskell, the JavaScript GHCs, which have no
  # profiling libraries anyway) are used as they are.
  smallOf = ghc: if ghc ? split-build then ghc.small else ghc;

  # One cabal for every shell on a system: haskell.nix's own (the
  # stable-haskell fork, built with nixpkgs' GHC), which Hydra builds anyway.
  v2-cabal-install = pkgs.pkgsBuildBuild.haskell-nix.v2-cabal-install;
  # On macOS the cabal binary links its Haskell libraries statically but
  # keeps their store paths as strings (the install directories of the
  # generated Paths_* modules).  Those make the libraries, and through them
  # the nixpkgs GHC that built them (about 2.9 GiB with its docs), part of
  # every shell.  Nothing uses the paths at run time, so drop them, as
  # nixpkgs' justStaticExecutables does.  (remove-references-to re-signs
  # the binary on macOS.)  The Linux binary has no such references.
  cabal =
    if !pkgs.stdenv.hostPlatform.isDarwin then v2-cabal-install
    else pkgs.runCommand "${v2-cabal-install.name}-without-library-references" {
      nativeBuildInputs = [ pkgs.buildPackages.removeReferencesTo ];
      inherit (v2-cabal-install) meta;
    } ''
      cp -r ${v2-cabal-install} $out
      chmod -R u+w $out
      libs=$(grep -aho '/nix/store/[a-z0-9]\{32\}-[A-Za-z0-9._+-]*-lib-[A-Za-z0-9._+-]*' -r $out | sort -u)
      echo "removing references to:" $libs
      find $out -type f | while read -r f; do
        for lib in $libs; do remove-references-to -t "$lib" "$f"; done
      done
      $out/bin/cabal --numeric-version
    '';

  # HLS and hlint, built with the shell's small GHC: HLS keeps a reference to
  # the GHC it was built with (ghc-paths), so built with the full one it
  # would bring that back into the shell.  HLS only where CI builds it (see
  # build.nix).
  toolsFor = c:
    let
      ghc = compilerFor "native" c;
      between = a: b: builtins.compareVersions ghc.version a >= 0 && builtins.compareVersions ghc.version b < 0;
      args = {
        inherit evalSystem;
        compilerSelection = p: lib.mapAttrs (_: smallOf) p.haskell-nix.compiler;
      };
      hls = between "9.0" "9.15" && !(between "9.14.2" "9.14.3") && !(ghc.isStableHaskell or false);
      # hlint's latest release (its ghc-lib-parser) does not support 9.14 yet.
      hlint = builtins.compareVersions ghc.version "9.14" < 0;
    in lib.optional hls (pkgs.haskell-nix.tool (resolve c) "haskell-language-server" args)
      ++ lib.optional hlint (pkgs.haskell-nix.tool (resolve c) "hlint" args);

  # A stable-haskell GHC's cross compilers have no boot libraries of their
  # own (haskell.nix builds them per project), so a plain one in a shell
  # cannot build anything: those get native shells only.
  #
  # And no `js` for GHC 9.10, which ci.nix leaves out too (its JavaScript
  # programs abort at start-up with current emscripten: "'HEAP8' was not
  # exported").
  targetsFor = c:
    let ghc = compilerFor "native" c;
    in if ghc.isStableHaskell or false then [ "native" ]
    else lib.filter (t: !(t == "js"
      && builtins.compareVersions ghc.version "9.10" >= 0
      && builtins.compareVersions ghc.version "9.11" < 0)) targets;

  iog = {
    native = import ./iog.nix { inherit pkgs; };
    static = import ./iog.nix { pkgs = targetPkgs.static; };
  };

  # The C libraries a shell links against (shell.nix uses the same).
  cLibs = target: let p = targetPkgs.${target}; in
    if target == "js" then []
    else if target == "static" then [ (p.openssl.override { static = true; }) p.pcre2 p.zlib ]
    else [ p.openssl p.pcre2 p.zlib ];

  # The build machine's tools a cross shell gets (shell.nix).  Usually the
  # same derivations as the base layer's, but not always (on macOS the
  # JavaScript package set's curl is another one), so the target layers list
  # them too: whatever is not in base lands there rather than in each
  # shell's env layer.
  crossBuildTools = target: with targetPkgs.${target}.buildPackages;
    [ curl cacert perl which openssl ];

  # A layer is named by a small derivation that refers to its roots.  With
  # their `dev`, `bin` and `lib` outputs: a shell's build inputs bring those
  # in (stdenv picks `dev` for buildInputs, which propagates the rest).
  mkLayer = name: parents: roots: {
    inherit name parents;
    marker = pkgs.writeTextFile {
      name = "devx-layer-${name}";
      text = lib.concatMapStrings (r: "${r}\n")
        (lib.unique (lib.concatMap (r: [ r (lib.getDev r) (lib.getBin r) (lib.getLib r) ]) roots));
    };
  };

  layers = {
    base = mkLayer "base" [] ([
      pkgs.stdenv pkgs.bash cabal pkgs.stdenv.cc.cc.lib pkgs.curl pkgs.cacert
      pkgs.pkg-config pkgs.perl pkgs.which
    ] ++ cLibs "native");
    # The cross target's C toolchain (and, for static, its libraries).
    target-static = mkLayer "target-static" [ "base" ]
      ([ targetPkgs.static.stdenv targetPkgs.static.pkgsBuildHost.pkg-config ] ++ cLibs "static"
        ++ crossBuildTools "static");
    # emscripten (with its clang, llvm, binaryen, openjdk and python: about
    # 3 GiB) is the JavaScript GHCs' C toolchain; shared here rather than
    # repeated in each compiler's layer.
    target-js = mkLayer "target-js" [ "base" ]
      ([ targetPkgs.js.stdenv targetPkgs.js.pkgsBuildHost.pkg-config targetPkgs.js.buildPackages.nodejs
        targetPkgs.js.pkgsBuildBuild.emscripten ] ++ crossBuildTools "js");
    iog = mkLayer "iog" [ "base" ] (iog.native.libraries ++ iog.native.tools);
    iog-static = mkLayer "iog-static" [ "base" "target-static" ] iog.static.libraries;
  } // lib.listToAttrs (lib.concatMap (c:
    map (target: lib.nameValuePair "ghc-${c}${suffix target}"
      (mkLayer "ghc-${c}${suffix target}" ([ "base" ] ++ lib.optional (target != "native") "target-${target}")
        [ (smallOf (compilerFor target c)) ]))
      (targetsFor c)
    ++ lib.optional (toolsFor c != []) (lib.nameValuePair "tools-${c}"
      (mkLayer "tools-${c}" [ "base" "ghc-${c}" ] (toolsFor c))))
    compilers);

  # Every shell of every compiler and target.  `layers` lists ancestors
  # before descendants.
  shellSpecs = lib.listToAttrs (lib.concatMap (c: lib.concatMap (target:
    let
      ghcLayers = [ layers.base ] ++ lib.optional (target != "native") layers."target-${target}"
        ++ [ layers."ghc-${c}${suffix target}" ];
      iogLayers = if target == "static" then [ layers.iog layers.iog-static ] else [ layers.iog ];
      spec = tools: withIog: lib.nameValuePair
        "${c}${suffix target}${lib.optionalString tools "-tools"}${lib.optionalString withIog "-iog"}" {
          compiler = c;
          inherit target tools;
          iog = withIog;
          layers = ghcLayers ++ lib.optional tools layers."tools-${c}" ++ lib.optionals withIog iogLayers;
        };
      hasTools = target == "native" && toolsFor c != [];
    in [ (spec false false) ]
      ++ lib.optional (target != "js") (spec false true)
      ++ lib.optionals hasTools [ (spec true false) (spec true true) ])
    (targetsFor c)) compilers);

  shells = lib.mapAttrs (name: spec: import ./shell.nix {
    inherit name cabal;
    inherit (spec) target;
    pkgs = targetPkgs.${spec.target};
    ghc = smallOf (compilerFor spec.target spec.compiler);
    iog = if !spec.iog then null
      else { inherit (iog.${if spec.target == "static" then "static" else "native"}) libraries; inherit (iog.native) tools; };
    tools = lib.optionals spec.tools (toolsFor spec.compiler);
    libs = cLibs spec.target;
  }) shellSpecs;

  envs = lib.mapAttrs (_: shell: import ./env-script.nix { inherit pkgs shell; }) shells;

  bundles = lib.mapAttrs (name: spec:
    let full = compilerFor spec.target spec.compiler;
    in import ./bundle.nix {
      inherit pkgs name;
      inherit (spec) layers;
      inherit (config) maxEnvLayerNarSize;
      compiler-nix-name = spec.compiler;
      env = envs.${name};
      # The full GHC must not sneak back in (e.g. through a tool that keeps
      # the GHC it was built with).
      forbidden = lib.optionals (full ? split-build)
        [ full full.split-build.prof full.split-build.doc ];
    }) shellSpecs;

  # This system's shells, for the publishing workflow: a Hydra build product,
  # so the workflow can read it without Nix.
  catalogue = pkgs.runCommand "devx-catalogue-${system}" {
    json = builtins.toJSON {
      inherit system;
      shells = lib.mapAttrs (_: spec: { inherit (spec) compiler target iog tools; }) shellSpecs;
    };
    passAsFile = [ "json" ];
  } ''
    mkdir -p $out/nix-support
    cp $jsonPath $out/catalogue.json
    echo "file catalogue $out/catalogue.json" > $out/nix-support/hydra-build-products
  '';
in {
  inherit pkgs targetPkgs shells envs bundles catalogue layers;
  hydraJobs = bundles // {
    inherit catalogue;
    required = pkgs.releaseTools.aggregate {
      name = "devx-${system}";
      constituents = lib.attrValues bundles;
    };
  };
}

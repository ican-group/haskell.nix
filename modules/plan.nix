{ lib, config, options, pkgs, pkgconfPkgs, haskellLib, ... }:

with lib;
with types;

let
  # Each definition of `localPackages`/`projectPackages` (or each element of a
  # list given as one) is kept, with the file it came from, so that it can be
  # imported (conditionally) into each package's submodule, where the usual
  # merging (and `mkForce` etc.) happens and errors point at that file.
  packageConfigs = mkOptionType {
    name = "packageConfigs";
    description = "package options (as for packages.<name>), or a module function returning them";
    check = x: isAttrs x || isFunction x
      || isList x && all (y: isAttrs y || isFunction y) x;
    merge = _loc: defs: concatMap
      (d: map (value: { inherit (d) file; inherit value; }) (toList d.value))
      defs;
    emptyValue = { value = []; };
  };

  # A module applying the definition `d` to a package when `cond` holds for
  # the package's config.  A function definition is given the module
  # arguments it asks for (`pkgs`, `hsPkgs`, ...) like any module.
  packageConfigIf = cond: d: setDefaultModuleLocation d.file (
    if isFunction d.value
      then setFunctionArgs
        (args: { config = mkIf (cond args.config) (d.value args); })
        (functionArgs d.value // { config = false; })
      else { config, ... }: { config = mkIf (cond config) d.value; });

  # Inherited options.
  #
  # The options of component-options.nix and package-options.nix are set
  # globally, per package and per component, and each level inherits the
  # values of the level above unless it sets its own.  They are declared
  # only once, here, and not again in every package and component submodule
  # (a package set has hundreds of each, and every option declared in one
  # is merged for it).  Packages and components get them from their
  # freeform type instead, `inheritingType`, which merges the definitions a
  # package (or component) has for them with the values of the level above
  # as `mkDefault` definitions.  Passing those values down as `mkDefault`
  # definitions to options declared at every level is how this used to work.
  inheritedNames = builtins.attrNames (
       (import ./component-options.nix { inherit pkgs lib haskellLib; }).options
    // (import ./package-options.nix { inherit lib haskellLib; }).options);
  inheritedSet = genAttrs inheritedNames (_: null);

  # The values of the inherited options at `loc`, from the values of the
  # level above (`parent`) and the definitions at `loc`, by option name.
  resolveInherited = loc: parent: defs:
    parent // mapAttrs (k: ds:
      (lib.modules.mergeDefinitions (loc ++ [ k ]) options.${k}.type
        ([ { file = "the value ${showOption loc} inherits"; value = mkDefault parent.${k}; } ] ++ ds)).mergedValue
    ) defs;

  # The freeform type of a package or component whose level above has the
  # inherited option values `parent`, and whose own options are `opts`.
  # Its value has every inherited option (which `inheritingModule` makes
  # sure is computed even without a definition), so the package's (or
  # component's) modules can read them from `config` too.  A definition of
  # anything else is for an option that does not exist.  The module system
  # reports those when the submodule's value is used (but not when its own
  # modules read their `config`, which may be what the error message
  # shows), so the error goes in `__unknownOptions`, for
  # `checkUnknownOptions` to raise when the package or component is used.
  inheritingType = parent: opts: mkOptionType {
    name = "inheritedOptions";
    merge = loc: defs:
      let
        byName = zipAttrsWith (_: vs: vs)
          (map (def: mapAttrs (_: value: { inherit (def) file; inherit value; }) def.value) defs);
      in resolveInherited loc parent (builtins.intersectAttrs inheritedSet byName)
        // optionalAttrs (builtins.removeAttrs byName (inheritedNames ++ [ "__inherit" ]) != {}) {
          __unknownOptions = unknownOptionError loc opts defs;
        };
  };
  # A package or component (the value of its submodule), or the error for
  # the definitions it has for options that do not exist.
  checkUnknownOptions = v:
    if v != null && v ? __unknownOptions then v.__unknownOptions else v;
  inheritingModule = parent: { options, ... }: {
    freeformType = inheritingType parent options;
    # A definition with no option, so that the freeform type is used.
    config.__inherit = {};
  };

  # The error `evalModules` gives for the first definition in `defs` (the
  # freeform definitions of the submodule at `loc`, whose options are
  # `opts`) that is not for an option.  The freeform type gets each of
  # those nested from the top of the submodule, so the option tree is
  # followed down to the part that does not exist.
  unknownOptionError = loc: opts: defs:
    let
      # The paths (and values) in `value` that are not options in `os`.
      unmatched = path: os: value: concatLists (map (n:
          if path == [] && (n == "__inherit" || inheritedSet ? ${n}) then []
          else if os ? ${n} && !(isOption os.${n}) && isAttrs value.${n}
            then unmatched (path ++ [ n ]) os.${n} value.${n}
          else [ { prefix = path ++ [ n ]; value = value.${n}; } ]
        ) (builtins.attrNames value));
      firstDef = head (concatMap (def:
        map (u: u // { inherit (def) file; }) (unmatched [] opts def.value)) defs);
      optText = showOption (loc ++ firstDef.prefix);
      defText =
        builtins.addErrorContext
          "while evaluating the error message for definitions for `${optText}', which is an option that does not exist"
          (builtins.addErrorContext "while evaluating a definition from `${firstDef.file}'" (lib.options.showDefs [ firstDef ]));
      # The suggestions, as `evalModules` makes them.  (The inherited
      # options are declared at every level as far as it is concerned.)
      parentPath = lib.init firstDef.prefix;
      candidateNames = lib.remove "_module" (builtins.attrNames (
        attrByPath parentPath {} opts // lib.optionalAttrs (parentPath == []) inheritedSet));
      name = lib.last firstDef.prefix;
      suggestions = lib.take 3 (lib.sortOn (lib.strings.levenshtein name)
        (if length candidateNames < 100 then candidateNames
         else filter (lib.strings.levenshteinAtMost 2 name) candidateNames));
      showSuggestion = s: "`${showOption (loc ++ parentPath ++ [ s ])}'";
      suggestion =
        if suggestions == [] then ""
        else if length suggestions == 1 then "\n\nDid you mean ${showSuggestion (head suggestions)}?"
        else "\n\nDid you mean ${concatStringsSep ", " (map showSuggestion (lib.init suggestions))} or ${showSuggestion (lib.last suggestions)}?";
    in throw "The option `${optText}' does not exist. Definition values:${defText}${suggestion}";

  # The type of the components of a package whose inherited options have
  # the values `pkgInherited`.
  componentType = pkgInherited: submoduleWith {
    shorthandOnlyDefinesConfig = true;
    description = "submodule";
    modules = [
      ./component.nix
      { _module.args = { inherit pkgs haskellLib; }; }
      (inheritingModule pkgInherited)
    ];
  };

  globalInherited = builtins.intersectAttrs inheritedSet config;

  packageModuleArgs = {
    inherit pkgs pkgconfPkgs haskellLib;
    inherit (config) hsPkgs errorHandler;
    inherit (config.cabal) system compiler;
    inheritedLib = { inherit inheritedSet componentType checkUnknownOptions; };
  };

  # `localPackages` and `projectPackages` (see below).  Nothing is imported
  # (and `isLocal`/`isProject` is not looked at) unless they are used.
  localPackagesModule = {
    imports =
         map (packageConfigIf (c: c.package.isLocal)) config.localPackages
      ++ map (packageConfigIf (c: c.package.isProject)) config.projectPackages;
  };

  package = submoduleWith {
    shorthandOnlyDefinesConfig = true;
    description = "submodule";
    modules = [
      { _module.args = packageModuleArgs; }
      ./package.nix
      (inheritingModule globalInherited)
      localPackagesModule
    ];
  };

  # `package` with the per-package rules `rules` (see `overridesType`) in
  # front, where the module system puts them when it merges declarations.
  packageWithRules = rules:
    if rules == [] then package else package.substSubModules (rules ++ package.getSubModules);


  # Packages made from the plan.
  #
  # In a project made from a plan (plan.json, or a stack project's plan),
  # nearly all the definitions of `packages.*` come from the plan: the
  # package descriptions the plan's units point at, `planned.nix` and
  # `configure-args.nix`.  Only a few packages have more (from the
  # project's modules and haskell.nix's configuration-nix.nix).  Evaluating
  # a package submodule for every unit merges every option of every package
  # and component just to give the plan's values back.
  #
  # So `packages.<key>` only collects definitions (see `overridesType`), and
  # its value is made by `finalPackage`:
  #  * a unit of the plan without other definitions is made from the plan
  #    data directly (`rawPackage`), with the option declarations (read once,
  #    not per package) giving defaults, types and `apply` functions;
  #  * for one with other definitions, those are merged, option by option,
  #    together with the plan's definitions of the same options (in the
  #    order the module system would see them), on top of that;
  #  * anything this cannot do (a definition that declares options, sets
  #    `_module`, ...) is evaluated as a package submodule, as before.
  # With `rawPlanPackages = false` every package is a submodule.

  pkgOptionTree = package.getSubOptions [ "packages" "<name>" ];
  pkgDecls = builtins.removeAttrs pkgOptionTree [ "_module" "_freeformOptions" "components" "allComponent" ];
  compDecls = builtins.removeAttrs ((componentType {}).getSubOptions [ "packages" "<name>" "components" "<component>" ])
    [ "_module" "_freeformOptions" ];
  setupDefault = pkgOptionTree.components.setup.default;
  collections = [ "sublibs" "foreignlibs" "exes" "tests" "benchmarks" ];

  trivialTypes = { str = true; bool = true; int = true; unspecified = true; raw = true; anything = true; path = true; };
  noProperties = all (x: !(isAttrs x && x ? _type));

  # The value of an option of type `t` with the single definition `def`.
  # The same as `mergeDefinitions` with one definition, except that the
  # type's `check` is skipped for the plain values plan data is made of.
  fastTypeMerge = loc: t: def:
    let v = def.value; in
    if isAttrs v && v ? _type then
      (if v._type == "override" then fastTypeMerge loc t (def // { value = v.content; })
       else (lib.modules.mergeDefinitions loc t [ def ]).mergedValue)
    else if trivialTypes ? ${t.name} then v
    else if t.name == "nullOr" then (if v == null then null else fastTypeMerge loc t.nestedTypes.elemType def)
    else if t.name == "listOf" && isList v && trivialTypes ? ${t.nestedTypes.elemType.name} && noProperties v then
      (if t.filteringNulls or false then filter (x: x != null) v else v)
    else if t.name == "attrsOf" && isAttrs v && trivialTypes ? ${t.nestedTypes.elemType.name} && noProperties (attrValues v) then v
    else t.merge loc [ def ];

  applyOpt = d: v: if d ? apply then d.apply v else v;

  # The options declared in `decls`, from the (single, plain) definitions in
  # `vals`, or else from `defaults` or the declarations' own defaults.
  fastMerge = loc: decls: vals: defaults:
    mapAttrs (n: d:
      if isOption d then
        (if vals ? ${n} then applyOpt d (fastTypeMerge (loc ++ [ n ]) d.type { file = planFile; value = vals.${n}; })
         else if defaults ? ${n} then applyOpt d defaults.${n}
         else if d ? default then applyOpt d d.default
         # What `mergeDefinitions` gives an option without definitions.
         else if d.type.emptyValue ? value then d.type.emptyValue.value
         else throw "The option `${showOption (loc ++ [ n ])}' was accessed but has no value defined. Try setting the option.")
      else fastMerge (loc ++ [ n ]) d (vals.${n} or {}) (defaults.${n} or {})
    ) decls;

  planFile = "the plan (via ${toString ./plan.nix})";

  # Combine the plan's definitions of a component (lists are concatenated).
  mergeVals = a: b: a // b // mapAttrs (k: bv:
    let av = a.${k}; in if isList av && isList bv then av ++ bv else bv) (builtins.intersectAttrs b a);

  module = config.plan.pkg-def config.hackage.configs;
  pkgDefs = lib.filterAttrs (_n: v: v == null || v.revision != null) module.packages;

  # What the plan's package description (`revision`) of a package defines.
  revisionValue = key: revArgs: modArgs:
    let m = if revArgs == null || revArgs.revision == null
            then (abort "${key} has no revision!")
            else revArgs.revision (modArgs // {
              hsPkgs = modArgs.hsPkgs // (mapAttrs (l: _: modArgs.hsPkgs.${key}.components.sublibs.${l}) (m.components.sublibs or {}));
            });
    in m // { flags = m.flags // revArgs.flags or {}; };

  # The same as a module (with the flags as defaults, so that a module can
  # override them).
  revisionModule = key: revArgs: { system, compiler, flags, pkgs, hsPkgs, errorHandler, pkgconfPkgs, ... }@modArgs:
    let v = revisionValue key revArgs modArgs;
    in v // { flags = mapAttrs (_: mkDefault) v.flags; };

  # The config trees a module defines, with their position (depth and index
  # path) in the tree of modules, or null when the module needs the module
  # system (it declares options, sets `_module`, ...).
  modulePieces = args: depth: path: m:
    if isFunction m then
      (if asksForModuleSystemArgs m then null else modulePieces args depth path (m args))
    else if !(isAttrs m) then null
    else if m ? _type then (if elem m._type [ "if" "merge" "override" ] then [ { value = m; inherit depth path; } ] else null)
    else if (m.options or {}) != {} || m ? _module || m ? freeformType || m ? disabledModules then null
    else
      let
        imported = imap0 (i: modulePieces args (depth + 1) (path ++ [ i ])) (m.imports or []);
        own = if m ? config || m ? options then m.config or {}
              else builtins.removeAttrs m [ "_file" "key" "imports" "_class" "meta" ];
      in if any (x: x == null) imported || (isAttrs own && own ? _module) then null
         else [ { value = own; inherit depth path; } ] ++ concatLists imported;

  # Whether the module function `f` asks for an argument that only the
  # module system has (the submodule's own `options`, for instance).  A
  # package with such a module is evaluated as a submodule.
  asksForModuleSystemArgs = f:
    let fArgs = lib.functionArgs f;
    in any (a: fArgs ? ${a}) [ "options" "extendModules" "moduleType" "_prefix" "_class" ];

  # `evalModules` collects the tree of modules breadth first and then
  # reverses the list (`mergeModules prefix (reverseList ...)` in
  # lib/modules.nix), so it sees definitions deepest first, and in reverse
  # order within a depth.
  moduleOrder = a: b: a.depth > b.depth || (a.depth == b.depth && compareLists compare a.path b.path > 0);

  # The same as `lib.modules.pushDownProperties` (which is not to be used
  # outside lib/modules.nix).
  pushDownProperties = cfg:
    let mapIfAttrs = f: v: if isAttrs v then mapAttrs f v else v; in
    if cfg._type or "" == "merge" then concatMap pushDownProperties cfg.contents
    else if cfg._type or "" == "if" then map (mapIfAttrs (_: mkIf cfg.condition)) (pushDownProperties cfg.content)
    else if cfg._type or "" == "override" then map (mapIfAttrs (_: mkOverride cfg.priority)) (pushDownProperties cfg.content)
    else [ cfg ];

  # The definitions of an attribute set as definitions of its attributes.
  splitDefs = defs: zipAttrsWith (_: vs: vs) (concatMap (d:
      map (v: mapAttrs (_: value: { inherit (d) file plan; inherit value; }) v)
        (pushDownProperties d.value)) defs);

  hasUser = any (d: !d.plan);
  stripDefs = map (d: { inherit (d) file value; });

  # Whether the definitions `L` (split by attribute) define `path`.
  definesPath = L: path:
    path == [] || (L ? ${head path} && definesPath (splitDefs L.${head path}) (tail path));

  mergeOption = loc: d: hasDefault: default: defs:
    applyOpt d (lib.modules.mergeDefinitions loc d.type (
      optional hasDefault { file = "the default of ${showOption loc}"; value = mkOptionDefault default; }
      ++ stripDefs defs)).mergedValue;

  # `value` with the options in `decls` that have definitions in `L` other
  # than the plan's merged with all their definitions.
  overlay = loc: decls: defaults: value: L:
    value // mapAttrs (n: defs:
        let d = decls.${n}; in
        if isOption d
          then mergeOption (loc ++ [ n ]) d (defaults ? ${n} || d ? default) (defaults.${n} or d.default) defs
          else overlay (loc ++ [ n ]) d (defaults.${n} or {}) value.${n} (splitDefs defs)
      ) (filterAttrs (n: defs: decls ? ${n} && hasUser defs) L);

  # The paths of definitions in `L` (other than the plan's) that are not
  # options in `known`.  Only attribute names are looked at.
  unknownIn = loc: known: L:
    concatLists (mapAttrsToList (n: defs:
      if !(known ? ${n}) then [ { loc = loc ++ [ n ]; inherit defs; } ]
      else let d = known.${n}; in
        if isAttrs d && !(isOption d) then unknownIn (loc ++ [ n ]) d (splitDefs defs) else []
    ) (filterAttrs (_: hasUser) L));

  pkgKnown = pkgDecls // inheritedSet // { components = null; };
  compKnown = mapAttrs (_: _: null) compDecls // inheritedSet;

  # The config of the package `key` made from the plan, with the
  # definitions `userDefs` (null for none, otherwise
  # `{ rules, before, nameDefs, after }`, see `finalPackage`) merged.
  # Returns the config and whether the definitions need the module system.
  rawPackage = key: userDefs:
    let
      loc = [ "packages" key ];
      cfgArgs = config.plan-configure-args.${key} or {};
      planned = config.plan-planned.${key} or {};
      modArgs = packageModuleArgs // {
        inherit lib;
        inherit (result) flags;
        config = result;
        options = throw "`options` is not available for packages made from the plan (${key})";
        name = key;
      };
      m = if pkgDefs ? ${key} then revisionValue key pkgDefs.${key} modArgs else {};

      # The modules of the package submodule that define anything: the
      # per-package rules (in front of the submodule type's own modules),
      # `localPackagesModule` and the definitions of `packages.<key>`, each
      # as the module the submodule makes of it.
      topPieces = k: d:
        let
          ps =
            if d.rule or false then modulePieces modArgs 1 [ k ] d.value
            else if d.functionModule or false && !(isFunction d.value) then [ { inherit (d) value; depth = 2; path = [ k 0 ]; } ]
            else if isFunction d.value then modulePieces modArgs 2 [ k 0 ] d.value
            else if isAttrs d.value then [ { inherit (d) value; depth = 1; path = [ k ]; } ]
            else null;
        in if ps == null then null else map (x: x // { inherit (d) file; plan = d.plan or false; }) ps;
      pieceLists = if userDefs == null then [] else
        imap0 topPieces (
             map (r: { file = "per-package rule"; value = r; rule = true; }) userDefs.rules
          ++ optional (localPackagesModule.imports != [])
               { file = toString ./plan.nix; value = localPackagesModule; rule = true; }
          ++ packageDefs key userDefs m);
      L = if userDefs == null then {} else splitDefs (sort moduleOrder (concatLists pieceLists));
      userL = filterAttrs (_: hasUser) L;
      CL = splitDefs (L.components or []);
      userCL = filterAttrs (_: hasUser) CL;

      needsModuleSystem = userDefs != null && (
           any (x: x == null) pieceLists
        || userL ? allComponent || userL ? _module
        || (userCL ? setup && !(compVals ? setup))
        || any (defs: any (d: !d.plan && isFunction d.value) defs)
             (attrValues (builtins.intersectAttrs { library = null; setup = null; } userCL)
              ++ concatMap (c: attrValues (splitDefs (userCL.${c} or []))) collections)
        # Definitions for options that do not exist, so that the module
        # system reports them.  (Last: `unknown` needs the component
        # definitions to be attribute sets, not functions.)
        || unknown != []);

      # The package's inherited options: the plan's values (the description
      # is a function module, so its definitions come first) and then the
      # definitions in `L`.
      pkgInherited0 = resolveInherited loc globalInherited (zipAttrsWith (_: vs: vs) [
        (mapAttrs (_: value: { file = planFile; inherit value; }) (builtins.intersectAttrs inheritedSet m))
        (mapAttrs (_: value: { file = "plan.json configure-args"; inherit value; }) (builtins.intersectAttrs inheritedSet cfgArgs))
      ]);
      userInherited = mapAttrs (_: stripDefs) (builtins.intersectAttrs inheritedSet userL);
      pkgInherited = pkgInherited0
        // builtins.intersectAttrs userInherited (resolveInherited loc globalInherited userInherited);

      pkgVals = builtins.removeAttrs m [ "components" ] // {
        package = recursiveUpdate (m.package or {}) (planned.package or {});
      };
      pkgDefaults = import ./package-defaults.nix { inherit pkgs haskellLib; } {
        config = result;
        isDefined = path: hasAttrByPath path pkgVals || definesPath L path;
      };

      compVals = zipAttrsWith (n: vs:
          if elem n collections
            then zipAttrsWith (_: foldl' mergeVals {}) vs
            else foldl' mergeVals {} vs)
        [ (planned.components or {}) (m.components or {}) ];

      mkComp = cloc: vals:
        fastMerge cloc compDecls vals {}
        // resolveInherited cloc pkgInherited
             (mapAttrs (_: value: [ { file = planFile; inherit value; } ]) (builtins.intersectAttrs inheritedSet vals));

      # `comp` with the definitions `defs` (other than the plan's) merged.
      overlayComp = cloc: comp: defs:
        comp // mapAttrs (k: ds:
            if compDecls ? ${k} then mergeOption (cloc ++ [ k ]) compDecls.${k} (compDecls.${k} ? default) (compDecls.${k}.default or null) ds
            else if inheritedSet ? ${k} then
              (lib.modules.mergeDefinitions (cloc ++ [ k ]) options.${k}.type
                ([ { file = "the value ${showOption cloc} inherits"; value = mkDefault pkgInherited.${k}; } ] ++ stripDefs ds)).mergedValue
            else throw "unreachable: ${showOption (cloc ++ [ k ])} is in `unknown`"
          # (A component submodule sees its definitions in reverse.)
          ) (filterAttrs (_: hasUser) (splitDefs (reverseList defs)));

      components0 = {
        setup = mkComp (loc ++ [ "components" "setup" ]) (compVals.setup or setupDefault);
        library = if compVals ? library then mkComp (loc ++ [ "components" "library" ]) compVals.library else null;
      } // genAttrs collections (c:
        mapAttrs (n: mkComp (loc ++ [ "components" c n ])) (compVals.${c} or {}));

      components = components0 // mapAttrs (c: defs:
          let cloc = loc ++ [ "components" c ]; in
          if c == "library" || c == "setup" then
            overlayComp cloc (if components0.${c} == null then mkComp cloc {} else components0.${c}) defs
          else if elem c collections then
            components0.${c} // mapAttrs (n: ds:
                overlayComp (cloc ++ [ n ]) (components0.${c}.${n} or (mkComp (cloc ++ [ n ]) {})) ds
              ) (filterAttrs (_: hasUser) (splitDefs defs))
          else throw "unreachable: ${showOption cloc} is in `unknown`"
        ) userCL;

      # As `config.allComponent` and the option's `apply` in package.nix.
      allComponent =
        let
          all = (componentType pkgInherited).merge (loc ++ [ "allComponent" ])
            (map (c: { file = planFile; value = builtins.removeAttrs c [ "preCheck" "postCheck" "keepConfigFiles" "keepGhc" "keepSource" ]; })
              (filter (c: c.buildable && c.planned) (haskellLib.getAllComponents result)));
        in all // {
          depends = builtins.filter (p: p.identifier != result.package.identifier) all.depends;
        };

      unknown = unknownIn loc pkgKnown L
        ++ concatLists (mapAttrsToList (c: defs:
          let cloc = loc ++ [ "components" c ]; in
          if c == "library" || c == "setup" then unknownIn cloc compKnown (splitDefs defs)
          else if elem c collections then
            concatLists (mapAttrsToList (n: ds: unknownIn (cloc ++ [ n ]) compKnown (splitDefs ds))
              (filterAttrs (_: hasUser) (splitDefs defs)))
          else [ { loc = cloc; inherit defs; } ]) userCL);
      top = overlay loc pkgDecls pkgDefaults (fastMerge loc pkgDecls pkgVals pkgDefaults) L;

      result = top // pkgInherited // { inherit components allComponent; };
    in { inherit result needsModuleSystem; };

  # Per-package rules: modules a project adds to every package with
  #   options.packages = genAttrs config.package-keys (_: mkOption { type = submodule rule; });
  # `overridesType` collects them.  A package only needs them merged when
  # one is active for it (looked at with the config made from the plan).
  isActive = v:
    if !(isAttrs v) || isFunction v then true
    else if v ? _type then
      (if v._type == "if" then v.condition && isActive v.content
       else if v._type == "merge" then any isActive v.contents
       else if v._type == "override" || v._type == "order" then isActive v.content
       else true)
    else if v ? options || v ? imports then true
    else if v ? config then isActive v.config
    else v != {};

  ruleActive = key: raw: rule:
    if rule ? imports && length rule.imports == 1 then ruleActive key raw (head rule.imports)
    else if isFunction rule
      then asksForModuleSystemArgs rule
        || isActive (rule (packageModuleArgs // { inherit lib; inherit (raw) flags; config = raw; options = {}; name = key; }))
      else isActive rule;

  # The type of `packages.<key>`.  It only collects the definitions, and
  # the per-package rules from the other declarations of the option; the
  # value is made by `finalPackage`.
  overridesType = rules: mkOptionType {
    name = "haskellPackage";
    description = "Haskell package";
    merge = _loc: _defs: null;
    functor = (types.defaultFunctor "haskellPackage") // {
      payload = rules;
      binOp = a: b: a ++ b;
      type = overridesType;
    };
    typeMerge = f:
      # Wrap the rules the way merging submodule declarations does (which
      # also puts their definitions before the package's own).
      if f.name == "submodule" then overridesType (rules ++ map (m: { _file = "per-package rule"; imports = [ m ]; }) f.payload.modules)
      else if f.name == "haskellPackage" then overridesType (rules ++ f.payload)
      else null;
  };

  ownDefsOf = key:
    let o = options.packages.${key};
    in if o.highestPrio >= 1500 then [] else o.definitionsWithLocations;

  finalPackage = key:
    let
      entry = config.plan-json-by-id.${key} or null;
      pkgName = if entry != null then entry.pkg-name else null;
      own = ownDefsOf key;
      isAfter = d: hasSuffix "/modules/configuration-nix.nix" (toString d.file);
      userDefs = {
        rules = options.packages.${key}.type.functor.payload or [];
        before = filter (d: !isAfter d) own;
        after = filter isAfter own;
        # Definitions of `packages.<pkg-name>` apply to every unit of the package.
        nameDefs =
          if pkgName != null && pkgName != key && options.packages ? ${pkgName}
            then ownDefsOf pkgName else [];
      };
      raw = (rawPackage key null).result;
      useRaw = entry != null;
      touched = own != [] || userDefs.nameDefs != []
        || (!useRaw && (pkgDefs ? ${key}))
        || (useRaw && (any (ruleActive key raw) userDefs.rules
                       || any (d: d.cond raw) localPackagesConds));
      fast = rawPackage key userDefs;
      hasDefs = own != [] || userDefs.nameDefs != [] || pkgDefs ? ${key}
        || config.plan-planned ? ${key} || config.plan-configure-args ? ${key};
      # A key without definitions has the value a submodule option gets
      # without definitions: the submodule's config without them.
      emptyPackage = (packageWithRules userDefs.rules).emptyValue.value;
    in
      if !config.rawPlanPackages then (if hasDefs then modulePackage key userDefs else emptyPackage)
      else if !touched then (if useRaw then raw else emptyPackage)
      # A name that is not a unit of the plan only has its own definitions.
      else if (useRaw || !(pkgDefs ? ${key})) && !fast.needsModuleSystem then fast.result
      else modulePackage key userDefs;

  localPackagesConds =
       map (_: { cond = c: c.package.isLocal; }) config.localPackages
    ++ map (_: { cond = c: c.package.isProject; }) config.projectPackages;

  # The definitions of `packages.<key>` in the order the module system gives
  # them (the reverse of the order of the package set's modules, see
  # `moduleOrder`): haskell.nix's configuration-nix.nix (the last module),
  # this module (the plan's package description), planned.nix, the
  # definitions by package name, configure-args.nix and then the project's
  # own.  `revision` is the description's value when it is already known.
  packageDefs = key: { before, nameDefs, after, ... }: revision:
       after
    ++ optional (pkgDefs ? ${key}) {
         file = planFile; plan = true;
         # A function module, also when given as its value.
         functionModule = true;
         value = if revision == null then revisionModule key pkgDefs.${key}
                 else revision // { flags = mapAttrs (_: mkDefault) revision.flags; };
       }
    ++ optional (config.plan-planned ? ${key}) { file = "plan.json (planned.nix)"; plan = true; value = config.plan-planned.${key}; }
    ++ nameDefs
    ++ optional (config.plan-configure-args ? ${key}) { file = "plan.json configure-args"; plan = true; value = config.plan-configure-args.${key}; }
    ++ before;

  # The package evaluated as a submodule (with all its definitions).
  modulePackage = key: userDefs: checkUnknownOptions (
    (packageWithRules userDefs.rules).merge [ "packages" key ]
      (map (d: { inherit (d) file value; }) (packageDefs key userDefs null)));

  packagesDescription = ''
    The packages of the package set (see the `packages.<name>.*` options),
    by name, and with a plan.json-based project also by unit id.  Setting an
    option on `packages.<name>` sets it on every unit of that package.
  '';

in
{
  imports = [
    ./component-options.nix
    ./package-options.nix
  ];

  # Global options. These are passed down to the package level, and from there to the
  # component level, unless specifically overridden.  Depending on the flag flags are
  # combined or replaced. We seed the package Options with an empty set forcing the
  # default values.
  options = {
    plan-json = mkOption {
      internal = true;
      description = "The project's `plan.json` (cabal projects only).";
      type = attrsOf unspecified;
    };
    localPackages = mkOption {
      type = packageConfigs;
      default = [];
      description = ''
        Package options applied to every package with `package.isLocal` set:
        the project's own packages and those from `source-repository-package`
        stanzas (or `extra-deps` with a git/local location for stack).  For
        example `localPackages = { doHaddock = false; };`.  It may also be a
        module function (taking `config`, `lib`, `pkgs`, ... of the package),
        as long as it does not decide which options to set from the
        package's `config`, or a list of these.
      '';
    };
    projectPackages = mkOption {
      type = packageConfigs;
      default = [];
      description = ''
        Like `localPackages`, but only for packages with `package.isProject`
        set: the project's own packages, not those from
        `source-repository-package` stanzas.  For example, to build them with
        `-Werror` (only in the Nix build, not when using `cabal` in a shell):
        `projectPackages = { ghcOptions = [ "-Werror" ]; };`.
      '';
    };
    use-package-keys = mkOption {
      internal = true;
      description = ''
        Declare `packages` as one option per entry of `package-keys` (which
        evaluates faster) rather than as an `attrsOf` option.
      '';
      type = bool;
      default = true;
    };
    package-keys = mkOption {
      internal = true;
      description = "The names (and unit ids) `packages` has entries for.";
      type = listOf str;
      default = [];
    };
    # Map from canonical pkg-name to the list of plan ids
    # (haskell.nix's per-instance UnitIDs) under that name.  A given
    # name can have multiple ids — e.g. when the plan holds several
    # instances that differ only in their dep UnitIDs, or when a
    # multi-component package is split into per-component entries.
    # Consumers looking for "all configurations of this canonical
    # package" should iterate through these ids and read from
    # `config.packages.${id}` so lookups are unambiguous without
    # relying on name-only matches against `config.packages`.
    package-ids-by-name = mkOption {
      internal = true;
      description = "The plan's unit ids for each package name.";
      type = attrsOf (listOf str);
      default = {};
    };
    # `plan-json.install-plan` indexed by plan id, so consumers
    # can look a single plan entry up by its id with attrset
    # lookup (O(log N)) rather than scanning the install-plan
    # list linearly.
    plan-json-by-id = mkOption {
      internal = true;
      description = "The `plan.json` entries, by unit id.";
      type = attrsOf unspecified;
      default = {};
    };
    # The same index preferring the fork's BUILD-stage twins on id
    # collisions (setup scopes are build-stage; see
    # modules/install-plan/override-package-by-name.nix).
    plan-json-by-id-build = mkOption {
      internal = true;
      description = ''
        The `plan.json` entries of the build stage of a two-stage plan, by
        unit id.
      '';
      type = attrsOf unspecified;
      default = {};
    };
    # Data the v2 builder derives once per project (the configure-args
    # translation and the doc-enabled package set).  Computed in
    # `modules/install-plan/override-package-by-name.nix` and shared
    # across all slices so the v2 builder doesn't re-scan the whole plan
    # (and re-run the configure-arg regexes) once per component.
    plan-json-v2-globals = mkOption {
      internal = true;
      description = ''
        Project-wide settings the `builderVersion = 2` slices share, taken
        from the plan.
      '';
      type = unspecified;
      default = {};
    };
    plan-planned = mkOption {
      internal = true;
      description = ''
        What `packages` takes from each unit of plan.json (by unit id): the
        planned components and the package identifier.
      '';
      type = types.raw;
      default = {};
    };
    plan-configure-args = mkOption {
      internal = true;
      description = ''
        The package options each unit of plan.json (by unit id) gets from
        its `configure-args`.
      '';
      type = types.raw;
      default = {};
    };
    rawPlanPackages = mkOption {
      internal = true;
      type = bool;
      default = true;
      description = ''
        Make the configs of the packages in the plan straight from the plan,
        rather than by evaluating a package submodule for each, and merge the
        definitions of `packages.<name>` into them option by option.  The
        result is the same (the `raw-plan-packages` test checks this) in much
        less time and memory.  `false` evaluates every package as a
        submodule.
      '';
    };
    packages = if !config.use-package-keys
      then mkOption {
        type = attrsOf package;
        apply = mapAttrs (_: checkUnknownOptions);
        description = packagesDescription;
      }
      else genAttrs config.package-keys (key:
          mkOption {
            type = overridesType [];
            default = {};
            apply = _: finalPackage key;
            description = packagesDescription;
          });
    compiler = {
      version = mkOption {
        description = ''The compiler's version (for example `"9.6.7"`).'';
        type = str;
      };
      nix-name = mkOption {
        description = ''The compiler's haskell.nix name (for example `"ghc967"`).'';
        type = str;
      };
      packages = mkOption {
        type = attrsOf str;
        description = "The packages that come with the compiler, and their versions.";
      };
    };

    plan.pkg-def = mkOption {
      type = unspecified;
      visible = false;
      internal = true;
    };

    evalPackages = mkOption {
      type = unspecified;
      default = pkgs.pkgsBuildBuild;
      defaultText = "pkgs.pkgsBuildBuild";
      description = ''
        The `evalPackages` that will be used when building `hoogle` and shell tools.
      '';
    };
  };

  config = {
    inherit (module) compiler;
    # (`packages` gets the packages of `pkgDefs` in `finalPackage`.)
    package-keys = builtins.attrNames pkgDefs;
  };
}

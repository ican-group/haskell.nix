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

  package = submoduleWith {
    shorthandOnlyDefinesConfig = true;
    description = "submodule";
    modules = [
      {
        _module.args = {
          inherit pkgs pkgconfPkgs haskellLib;
          inherit (config) hsPkgs errorHandler;
          inherit (config.cabal) system compiler;
          inheritedLib = { inherit inheritedSet componentType checkUnknownOptions; };
        };
      }
      ./package.nix
      (inheritingModule (builtins.intersectAttrs inheritedSet config))
      # `localPackages` and `projectPackages` (see below).  Nothing is imported
      # (and `isLocal`/`isProject` is not looked at) unless they are used.
      {
        imports =
             map (packageConfigIf (c: c.package.isLocal)) config.localPackages
          ++ map (packageConfigIf (c: c.package.isProject)) config.projectPackages;
      }
    ];
  };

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
    packages = if !config.use-package-keys
      then mkOption {
        type = attrsOf package;
        apply = mapAttrs (_: checkUnknownOptions);
        description = packagesDescription;
      }
      else genAttrs config.package-keys (_n:
          mkOption {
            type = package;
            apply = checkUnknownOptions;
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

  config =
  let
    module = config.plan.pkg-def config.hackage.configs;
    addPackageKeys = x: x // { package-keys = builtins.attrNames x.packages; };
  in addPackageKeys {
    inherit (module) compiler;
    packages = lib.mapAttrs (name: { revision, ... }@revArgs: { system, compiler, flags, pkgs, hsPkgs, errorHandler, pkgconfPkgs, ... }@modArgs:

      let m = if revision == null
              then (abort "${name} has no revision!")
              else revision (modArgs // { hsPkgs = hsPkgs // (mapAttrs (l: _: hsPkgs.${name}.components.sublibs.${l}) (m.components.sublibs or {})); });
      in
        m // { flags = lib.mapAttrs (_: lib.mkDefault) (m.flags // revArgs.flags or {});
             }
    ) (lib.filterAttrs (_n: v: v == null || v.revision != null ) module.packages);
  };
}

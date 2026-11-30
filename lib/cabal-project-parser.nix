{ pkgs }:
let
  # Strip carriage returns so a cabal.project checked out with CRLF line
  # endings parses the same as one with LF endings.  Without this every
  # `splitString "\n"` below leaves a trailing "\r" on each line, silently
  # corrupting extracted values (locations, tags, subdirs, sha256 comments)
  # and block boundaries (see #1090).  Note: this drops string context, so
  # callers that need it (e.g. builtins.split's context trick) must derive it
  # from the original, un-normalised argument.
  normalizeCRLF = builtins.replaceStrings [ "\r\n" ] [ "\n" ];

  span = pred: list:
    let n = pkgs.lib.lists.foldr (x: acc: if pred x then acc + 1 else 0) 0 list;
    in { fst = pkgs.lib.lists.take n list; snd = pkgs.lib.lists.drop n list; };

  # A line cabal skips when it works out a stanza's layout: a blank line,
  # or a comment (but not the `--sha256:` "comment" haskell.nix reads).
  ignorableLine = s:
    builtins.match "[ \t]*" s != null
    || (builtins.match "[ \t]*--.*" s != null && builtins.match "[ \t]*--sha256.*" s == null);

  # Split the lines of a stanza body from the lines that follow it: like
  # `span inBlock`, except that a blank or comment line that is not indented
  # does not end the stanza when a later line of the stanza follows it.
  # cabal skips those lines, and stopping at them dropped the fields after
  # them (#1952).  Where no such line follows, this splits exactly as
  # `span inBlock` does, so project text that already parsed is unchanged.
  spanBlock = inBlock: list:
    let
      old = span inBlock list;
      x = span (s: inBlock s || ignorableLine s) list;
      # How many lines of `x.fst` there are up to and including its last
      # line that is in the stanza and not ignorable.
      lastField = pkgs.lib.foldl' pkgs.lib.max 0
        (pkgs.lib.imap1 (i: s: if inBlock s && !ignorableLine s then i else 0) x.fst);
      n = pkgs.lib.max (builtins.length old.fst) lastField;
    in { fst = pkgs.lib.lists.take n list; snd = pkgs.lib.lists.drop n list; };

  # Look for a index-state: field in the cabal.project file
  parseIndexState = rawCabalProject:
      let
        indexState = pkgs.lib.lists.concatLists (
          pkgs.lib.lists.filter (l: l != null)
            (builtins.map (l: builtins.match "^index-state: *(.*)" l)
              (pkgs.lib.splitString "\n" (normalizeCRLF rawCabalProject))));
      in
        pkgs.lib.lists.head (indexState ++ [ null ]);

  # Remove the indentation of the first line from all the lines
  unindent = blockLines: (pkgs.lib.foldl' ({matchString, out}: s:
    let
      m = builtins.match matchString s;
    in
      if m != null
        then {
          matchString = "(${builtins.head m})(.*)";
          out = out ++ [(builtins.elemAt m 1)];
        }
        else {
          inherit matchString out;
        }
    ) { matchString = "( *)(.*)"; out = []; } blockLines).out;

  # Strip comments except `--sha256`.  A line whose first non-blank text is
  # `--` is dropped entirely; otherwise only a `--` preceded by whitespace
  # starts a trailing comment.  (A greedy `(.*)--` would cut at the *last*
  # `--`, so `-- --sha256: ...` left `-- ` behind as a continuation line and
  # a URL such as `https://github.com/foo--bar` was truncated.)
  stripComments = blockLines: pkgs.lib.filter (s: s != "") (
    map (s:
      if pkgs.lib.hasPrefix "--sha256" s
        then s
      else if builtins.match "[ \t]*--.*" s != null
        then ""
      else builtins.head (builtins.split "[ \t]+--" s)
      ) blockLines
    );

  # Parse lines of a source-repository-package block
  parseBlockLines = blockLines:
    let
      # builtins.match strips string context. Capture the context from the input
      # lines so we can re-attach it to parsed values via string concatenation.
      # Using substring+concatenation instead of builtins.appendContext because
      # appendContext can fail for store paths that don't exist locally.
      contextStr = builtins.substring 0 0 (builtins.concatStringsSep "" blockLines);
    in (pkgs.lib.foldl' ({name, attrs}: s:
    let
      # Look for a new attribute name
      pair = builtins.match "([^ :]*): *(.*)" s;
      trim = x: let m = builtins.match "(.*[^ \t])[ \t]*" x;
        in pkgs.lib.optionalString (m != null) (contextStr + builtins.head m);

      # Function to build the next parse state when the attribute name is known
      nextState = name: value: {
          inherit name;
          # Support multi line attributes by appending the value to the named attribute
          attrs = attrs // {
            ${name} =
              if attrs ? ${name}
                then attrs.${name} + " " + value
                else value;
          };
        };
    in
      if pair != null
        then
          # First line of a new attribute
          nextState (builtins.head pair) (trim (builtins.elemAt pair 1))
        else
          if name != null
            then nextState name (contextStr + s) # Append another line to the current attribute
            else __trace "Expected attribute but found `${s}`" { inherit name attrs; }
    ) { name = null; attrs = {}; } (stripComments (unindent (
      # Drop blank and comment lines first, so the indentation `unindent`
      # takes from the first line is a field's.
      pkgs.lib.filter (s: !ignorableLine s) blockLines)))).attrs;

  # The `sha256map` hash for a stanza whose fields are `attrs`, with a trace
  # when it overrides a `--sha256` comment that says something else.
  sha256mapOverride = attrs: hash:
    if attrs ? "--sha256" && attrs."--sha256" != hash
      then __trace ("sha256map overrides the --sha256 comment for "
          + "${attrs.location or attrs.url or "a repository"}: "
          + "${attrs."--sha256"} -> ${hash}") hash
      else hash;

  # Gets data for all the repositories to fetch
  # A comment like
  #   --shar256: 003lm3pm0000hbfmii7xcdd9v20000flxf7gdl2pyxia7p014i8z
  # will be trated like a field and returned here
  # (used in call-cabal-project-to-nix.nix to create a fixed-output derivation)
  extractSourceRepoPackageData = _cabalProjectFileName: sha256map: repo:
    let
      refOrRev =
        if builtins.match "[0-9a-f]{40}" repo.tag != null
          then "rev"
          else "ref";
      # Strip context for attribute name lookups
      locationNoContext = builtins.unsafeDiscardStringContext repo.location;
      tagNoContext = builtins.unsafeDiscardStringContext repo.tag;
      map' = if sha256map == null then {} else sha256map;
      fromMap = map'.${locationNoContext}.${tagNoContext} or null;
    in {
    url = repo.location;
    "${refOrRev}" = repo.tag;
    # An explicit `sha256map` entry wins over a `--sha256` comment, so a
    # wrong comment in a `cabal.project` that cannot be edited (one from
    # Hackage, or another project's) can be corrected.  Without a comment a
    # `sha256map` that has the location but not the tag is an error.
    sha256 =
      if fromMap != null
        then sha256mapOverride repo fromMap
      else repo."--sha256" or (
        if map' ? ${locationNoContext}
          then throw "sha256map has ${locationNoContext} but no entry for its tag ${tagNoContext}"
          else null);
    subdirs = if repo ? subdir
      then pkgs.lib.filter (x: x != "") (pkgs.lib.splitString " " repo.subdir)
      else ["."];
  };

  # Parse a source-repository-package and return data of `type: git` repositories
  # See tests/unit.nix for examples of input and output.
  parseSourceRepositoryPackageBlock = cabalProjectFileName: sha256map: source-repo-override: indentation: block:
    let
      x = spanBlock (pkgs.lib.strings.hasPrefix (indentation + " ")) (pkgs.lib.splitString "\n" block);
      attrs = parseBlockLines x.fst;
      overrideSourceRepo = sourceRepo: (source-repo-override.${builtins.unsafeDiscardStringContext sourceRepo.url} or (pkgs.lib.id)) sourceRepo;
    in
      if attrs."type" or "" != "git"
        then {
          followingText = "\n" + indentation + "source-repository-package\n" + block;
        }
        else {
          inherit indentation;
          sourceRepo = overrideSourceRepo (extractSourceRepoPackageData cabalProjectFileName sha256map attrs);
          followingText = pkgs.lib.strings.concatStringsSep "\n" x.snd;
        };

  parseSourceRepositoryPackages = cabalProjectFileName: sha256map: source-repo-override: projectFile:
    let
      splitResult = builtins.split "\n( *)source-repository-package\n" ("\n" + normalizeCRLF projectFile);
      # builtins.split strips string context. Use substring to create a zero-length
      # string with the original context, then prepend it to carry context through
      # via concatenation (which doesn't validate paths like appendContext does).
      # (Derived from the un-normalised projectFile so the context is preserved.)
      contextStr = builtins.substring 0 0 projectFile;
      # Construct a list of strings with just the indentation amounts for each map
      indentations = builtins.concatLists (builtins.filter builtins.isList splitResult);
      blocks = builtins.filter builtins.isString (pkgs.lib.lists.drop 1 splitResult);
    in {
      initialText = contextStr + builtins.head splitResult;
      sourceRepos = pkgs.lib.zipListsWith (parseSourceRepositoryPackageBlock cabalProjectFileName sha256map source-repo-override)
        indentations blocks;
    };

  # A `file+noindex:` repository (#2296) is a directory of package tarballs
  # (`<pkg>-<version>.tar.gz`) with no index.  cabal lists it by reading every
  # tarball's `.cabal` file into a `noindex.cache`, which it writes into the
  # repository directory itself (or, with `#shared-cache`, into
  # `CABAL_DIR/packages/`).  Neither is writable when planning: the directory
  # is a store path, and so is the `CABAL_DIR` plan-to-nix runs with.
  #
  # So planning gets a copy of the directory (`copy`, made on the eval
  # platform: links to the tarballs) with its `noindex.cache` already made by
  # `cabal update`.  cabal never rewrites the cache of a `file+noindex`
  # repository once it exists, so it can read it in place.  The repository's
  # `url:` line is pointed at the copy, without `#shared-cache`
  # (`fixedBlock`).  plan-to-nix then records the copy's path, which
  # lib/call-cabal-project-to-nix.nix replaces with a name for the repository
  # (`noIndexPlaceholder`), so a materialized plan does not depend on it, and
  # lib/load-cabal-plan.nix builds each package from its tarball in the
  # directory itself (`dir`), fetched by the plan's hash, not from the copy.
  #
  # The v2 shell's `cabal.project.local` (`shellBlock`) points at the
  # directory itself with `#shared-cache` instead: the user's cabal makes its
  # own cache, in its own `CABAL_DIR`.
  #
  # The directory comes from `inputMap`, keyed by the URL as written or
  # without its `#...` fragment.  Nothing else on the URL's path can be read
  # inside the plan-to-nix build, so without an entry it is an error.
  noIndexPlaceholderPrefix = "haskell-nix-noindex-repo:";
  noIndexPlaceholder = name: noIndexPlaceholderPrefix + name;
  # The repository name in a placeholder from `plan.json`.
  noIndexRepoName = pkgs.lib.removePrefix noIndexPlaceholderPrefix;
  parseNoIndexRepositoryBlock = evalPackages: inputMap: nix-tools: name: url: firstLine: blockLines: followingLines:
    let
      urlNoContext = builtins.unsafeDiscardStringContext url;
      urlNoFragment = __head (pkgs.lib.splitString "#" urlNoContext);
      dir =
        if inputMap ? ${urlNoContext} then inputMap.${urlNoContext}
        else if inputMap ? ${urlNoFragment} then inputMap.${urlNoFragment}
        else throw ("The `file+noindex` repository `${name}` (${urlNoContext}) cannot be read "
          + "when planning.  Pass the directory in with "
          + "`inputMap = { \"${urlNoContext}\" = <path or derivation>; }`.");
      copy = evalPackages.runCommand name ({
        nativeBuildInputs = [ nix-tools.exes.cabal ] ++ evalPackages.haskell-nix.cabal-issue-8352-workaround;
        preferLocalBuild = true;
      }) ''
        # `nullglob`: an empty repository is a valid (empty) repository.
        shopt -s nullglob
        mkdir -p $out
        for f in ${dir}/*; do
          [ "''${f##*/}" = noindex.cache ] || ln -s "$f" $out/
        done
        HOME=$(mktemp -d)
        mkdir -p $HOME/.cabal
        cat <<EOF > $HOME/.cabal/config
        repository ${name}
          url: file+noindex:$out
        EOF
        cabal v2-update ${name}
        test -f $out/noindex.cache
      '';
      # The block with only the URL on its own `url:` line replaced.
      withUrl = newUrl: pkgs.lib.concatStringsSep "\n" ([ firstLine ]
        ++ map (line:
            if builtins.match "[[:space:]]+url:.*" line != null
              then builtins.replaceStrings [ url ] [ newUrl ] line
              else line)
          blockLines
        ++ followingLines);
    in {
      inherit name;
      # Nothing to add to the Hackage package set or to `CABAL_DIR`.
      hackage = {};
      repo = {};
      noIndexRepo = {
        inherit name dir copy;
        placeholder = noIndexPlaceholder name;
      };
      fixedBlock = withUrl "file+noindex:${copy}";
      shellBlock = withUrl "file+noindex:${dir}#shared-cache";
    };

  # Parse and replace repository
  # This works in a similar way to the `source-repository-package` but we are
  # able to simply replace the `repository` blocks with local `file:/nix/store` ones.
  # This works because `cabal configure` does not include any of the `/nix/sore/`
  # paths in the `plan.json` (so materialized plan-nix will still work as expected).
  # See tests/unit.nix for examples of input and output.
  parseRepositoryBlock = evalPackages: _cabalProjectFileName: sha256map: inputMap: nix-tools: block:
    let
      lines = pkgs.lib.splitString "\n" block;
      # The first line will contain the repository name.
      x = spanBlock (pkgs.lib.strings.hasPrefix " ") (__tail lines);
      attrs = parseBlockLines x.fst;
      # Strip context for attribute name lookups (context on attrs values
      # can cause "not allowed to refer to a store path" errors in attr names)
      urlNoContext = builtins.unsafeDiscardStringContext attrs.url;
      # As for a `source-repository-package`: a `sha256map` entry wins over a
      # `--sha256` comment.
      # (Only a string: a nested map under the same url is for a
      # `source-repository-package`.)
      fromMap = if sha256map == null then null else sha256map.${urlNoContext} or null;
      sha256 =
        if builtins.isString fromMap
          then sha256mapOverride attrs fromMap
          else attrs."--sha256" or null;
      name = builtins.unsafeDiscardStringContext (__head lines);
    in if pkgs.lib.hasPrefix "file+noindex:" urlNoContext
      then parseNoIndexRepositoryBlock evalPackages inputMap nix-tools name attrs.url (__head lines) x.fst x.snd
      else rec {
      # This is `some-name` from the `repository some-name` line in the `cabal.project` file.
      inherit name;
      # The $HOME/.cabal/packages/${name} after running `cabal v2-update` to download the repository
      repoContents = if inputMap ? ${urlNoContext}
        # If there is an input use it to make `file:` url and create a suitable `.cabal/packages/${name}` directory
        then evalPackages.runCommand name ({
          nativeBuildInputs = [ nix-tools.exes.cabal ] ++ evalPackages.haskell-nix.cabal-issue-8352-workaround;
          preferLocalBuild = true;
        }) ''
            HOME=$(mktemp -d)
            mkdir -p $HOME/.cabal/packages/${name}
            cat <<EOF > $HOME/.cabal/config
            repository ${name}
              url: file:${inputMap.${urlNoContext}}
              ${pkgs.lib.optionalString (attrs ? secure) "secure: ${attrs.secure}"}
              ${pkgs.lib.optionalString (attrs ? root-keys) "root-keys: ${attrs.root-keys}"}
              ${pkgs.lib.optionalString (attrs ? key-threshold) "key-threshold: ${attrs.key-threshold}"}
            EOF
            cabal v2-update ${name}
            cp -r $HOME/.cabal/packages/${name} $out
        ''
        else evalPackages.runCommand name ({
          nativeBuildInputs = [ nix-tools.exes.cabal evalPackages.curl ] ++ evalPackages.haskell-nix.cabal-issue-8352-workaround;
          LOCALE_ARCHIVE = pkgs.lib.optionalString (evalPackages.stdenv.buildPlatform.libc == "glibc") "${evalPackages.glibcLocales}/lib/locale/locale-archive";
          LANG = "en_US.UTF-8";
          preferLocalBuild = true;
        } // pkgs.lib.optionalAttrs (sha256 != null) {
          outputHashMode = "recursive";
          outputHashAlgo = "sha256";
          outputHash = sha256;
        }) ''
            HOME=$(mktemp -d)
            mkdir -p $HOME/.cabal/packages/${name}
            cat <<EOF > $HOME/.cabal/config
            repository ${name}
              url: ${attrs.url}
              ${pkgs.lib.optionalString (attrs ? secure) "secure: ${attrs.secure}"}
              ${pkgs.lib.optionalString (attrs ? root-keys) "root-keys: ${attrs.root-keys}"}
              ${pkgs.lib.optionalString (attrs ? key-threshold) "key-threshold: ${attrs.key-threshold}"}
            EOF
            export SSL_CERT_FILE=${evalPackages.cacert}/etc/ssl/certs/ca-bundle.crt
            cabal v2-update ${name}
            cp -r $HOME/.cabal/packages/${name} $out
        '';
      # Output of hackage-to-nix
      hackage = import (
        evalPackages.runCommand ("hackage-to-nix-" + name) {
          nativeBuildInputs = [ nix-tools.exes.hackage-to-nix ];
          LOCALE_ARCHIVE = pkgs.lib.optionalString (evalPackages.stdenv.buildPlatform.libc == "glibc") "${evalPackages.glibcLocales}/lib/locale/locale-archive";
          LANG = "en_US.UTF-8";
          preferLocalBuild = true;
        } ''
          mkdir -p $out
          hackage-to-nix $out ${repoContents}/01-index.tar ${attrs.url}
        '');
      # Directory to `lndir` when constructing a suitable $HOME/.cabal dir
      repo.${name} = repoContents;
    };

  parseRepositories = evalPackages: cabalProjectFileName: sha256map: inputMap: nix-tools: projectFile:
    let
      # This will leave the name of repository in the first line of each block
      blocks = pkgs.lib.splitString "\nrepository " ("\n" + normalizeCRLF projectFile);
      repoBlocks = builtins.map (parseRepositoryBlock evalPackages cabalProjectFileName sha256map inputMap nix-tools) (pkgs.lib.lists.drop 1 blocks);
      withBlocks = attr:
        if pkgs.lib.all (block: !(block ? ${attr})) repoBlocks
          then projectFile
          else pkgs.lib.removePrefix "\n" (pkgs.lib.concatStringsSep "\nrepository "
            ([ (__head blocks) ] ++ pkgs.lib.zipListsWith (text: block: block.${attr} or text)
              (pkgs.lib.lists.drop 1 blocks) repoBlocks));
    in {
      extra-hackages = pkgs.lib.lists.map (block: block.hackage) repoBlocks;
      repos = pkgs.lib.lists.foldl' (x: block: x // block.repo) {} repoBlocks;
      # The `file+noindex` repositories (see `parseNoIndexRepositoryBlock`).
      noIndexRepos = map (block: block.noIndexRepo) (pkgs.lib.filter (block: block ? noIndexRepo) repoBlocks);
      # The project text with each `file+noindex` repository's `url:` line
      # replaced (see `parseNoIndexRepositoryBlock`): pointing at its copy for
      # planning, or at the directory for the v2 shell.  Unchanged without any.
      fixedProjectFile = withBlocks "fixedBlock";
      shellProjectFile = withBlocks "shellBlock";
    };

in {
  inherit parseIndexState parseSourceRepositoryPackages parseRepositories
    noIndexRepoName
    # These are only exposed for tests
    parseSourceRepositoryPackageBlock parseRepositoryBlock;
}

# The sha256 hashes a `stack.yaml.lock` records for the URLs of its archive
# `extra-deps` and snapshots, as `{ "<url>" = "<sha256>"; }`.
#
# stack writes the lock next to the stack.yaml (`<stackYaml>.lock`).  Each
# item of its `packages:` and `snapshots:` lists has a `completed:` block,
# and for an archive or a snapshot fetched by URL that block holds the `url`
# and pantry's `sha256` of the file there (what `fetchurl` checks):
#
#   - completed:
#       name: acme-missiles
#       pantry-tree:
#         sha256: 614bc0cc...      (the unpacked tree, in pantry's format)
#         size: 226
#       sha256: e563d8b5...        (the archive file)
#       size: 1442
#       url: https://hackage.haskell.org/package/acme-missiles-0.3/acme-missiles-0.3.tar.gz
#       version: '0.3'
#     original:
#       url: https://hackage.haskell.org/package/acme-missiles-0.3/acme-missiles-0.3.tar.gz
#
# Git `extra-deps` have no such hash: their lock entries give the `commit`
# (already in the stack.yaml) and a `pantry-tree` key, which is not a Nix
# hash.  So they still need `# nix-sha256:` or `sha256map`.
#
# The lock is read at evaluation time, like the stack.yaml itself in
# `fetch-resolver.nix` (no import-from-derivation), in the layout stack
# writes: list items at column 0, the `completed:` keys four spaces in
# (`original:` may come first).  A lock left out by the source's filter
# (for instance an untracked one, with `cleanGit`) is not read, and a
# project without one gets `{}`.
{ lib }:
{ src, stackYaml ? "stack.yaml" }:
let
  srcDir = src.origSrcSubDir or src;
  lockPath = srcDir + "/${stackYaml}.lock";
  # `origSrcSubDir` (haskell.nix's `cleanSourceWith`) bypasses the filter,
  # so ask the filter about the lock.  Any other `src` is already filtered.
  inSource =
    builtins.pathExists lockPath
    && (!(src ? origSrcSubDir && src ? filter)
        || src.filter (toString lockPath) "regular");

  unquote = v:
    let m = builtins.match "'(.*)'|\"(.*)\"|(.*)" v;
    in lib.findFirst (x: x != null) v m;

  # The `url` and `sha256` of an item's `completed:` block.  `item` is the
  # text of one list item, without its leading `- `, so its first line is
  # `completed:` or `original:` and any later section header is indented
  # by two spaces.
  itemEntry = item:
    let
      step = st: line:
        let
          header = builtins.match "(  )?(completed|original):.*" line;
          field = builtins.match "    (url|sha256): *(.*[^ ]) *" line;
        in
          if header != null
            then st // { inCompleted = builtins.elemAt header 1 == "completed"; }
          else if st.inCompleted && field != null
            then st // { ${builtins.elemAt field 0} = unquote (builtins.elemAt field 1); }
          else if builtins.match " {0,3}[^ ].*" line != null
            then st // { inCompleted = false; }
          else st;
      e = builtins.foldl' step { inCompleted = false; }
        (map (lib.removeSuffix "\r") (lib.splitString "\n" item));
    in lib.optional (e ? url && e ? sha256) { name = e.url; value = e.sha256; };

  text = builtins.readFile lockPath;

  # The list items start with `- ` at the start of a line.
  items = builtins.filter builtins.isString
    (builtins.tail (builtins.split "\n- " ("\n" + text)));

  entries = if inSource then builtins.concatMap itemEntry items else [];

# `listToAttrs` keeps the first entry for a URL (an archive is listed once
# per `subdir`, with the same hash each time).  A lock with `url:` lines
# that yields nothing is not in the layout above (a lock with no URLs at
# all, for a `ghc-X.Y.Z` resolver and no archives, is fine).
in if inSource && entries == [] && builtins.match "(.*\n)? *url:.*" text != null
  then builtins.trace
    "haskell.nix: found no url/sha256 entries in ${toString lockPath} (not in the layout stack writes?), so it is not used"
    {}
  else builtins.listToAttrs entries

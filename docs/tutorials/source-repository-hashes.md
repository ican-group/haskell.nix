# Handling git repositories in projects

Both `stack.yaml` and `cabal.project` files can contain references
to git repositories containing the version of a particular package
that we wish to use.  This is mostly handled automatically by
`nix-tools` and `haskell.nix` however when we want to use a nix
system that is configured to use restricted mode (typically hydra)
it will need additional hashes for the referenced repositories.

When using `project`, `cabalProject` or `stackProject` functions
you can include the hash needed in a comment.

To calculate the hash use `nix-prefetch-git`:

```
$ nix-prefetch-git https://github.com/ican-group/haskell.nix.git bc01ebc05a8105035c9449943046b46c8364b932
...
{
  "url": "https://github.com/ican-group/haskell.nix.git",
  "rev": "bc01ebc05a8105035c9449943046b46c8364b932",
  "date": "2019-05-30T13:13:18+08:00",
  "sha256": "003lm3pm024vhbfmii7xcdd9v2rczpflxf7gdl2pyxia7p014i8z",
  "fetchSubmodules": false
}
```

## Cabal.project

Add a `--sha256` comment to the `cabal.project` file:

```
source-repository-package
  type: git
  location: https://github.com/ican-group/haskell.nix.git
  tag: bc01ebc05a8105035c9449943046b46c8364b932
  subdir: test/cabal-simple
  --sha256: 003lm3pm024vhbfmii7xcdd9v2rczpflxf7gdl2pyxia7p014i8z
```

## Stack

Add a `# nix-sha256` comment to the `stack.yaml` file:

```
extra-deps:
- git: https://github.com/ican-group/haskell.nix.git
  commit: bc01ebc05a8105035c9449943046b46c8364b932
  subdirs:
    - test/cabal-simple
  # nix-sha256: 003lm3pm024vhbfmii7xcdd9v2rczpflxf7gdl2pyxia7p014i8z
```

### Archives

Archive `extra-deps` (an `archive:` or `url:` entry, or a bare `http(s)`
URL) need a hash too.  Either pantry's `sha256` of the archive file, which
stack itself checks, or a `# nix-sha256` comment with the hash of the
unpacked archive will do (for a bare URL, use `sha256map`, below, with the
URL as the key and the `nix-sha256` as the value):

```
extra-deps:
- archive: https://hackage.haskell.org/package/acme-missiles-0.3/acme-missiles-0.3.tar.gz
  sha256: e563d8b524017a06b32768c4db8eff1f822f3fb22a90320b7e414402647b735b
- url: https://github.com/zoominsoftware/HaskellNet-SSL/archive/5b4f4ab49a6321b57f6dbeba64a7f4bb8ffa5cbc.tar.gz
  # nix-sha256: <nix-prefetch-url --unpack <url>>
```

When the stack.yaml gives neither, haskell.nix looks the archive's URL up in
the `stack.yaml.lock` file next to it (see below).  Without any hash it
fetches the archive with `builtins.fetchTarball`, which only works outside
pure evaluation (flakes and restricted mode need a hash).  An `archive:` path
that is not a URL is a local archive file, relative to the `stack.yaml` file.
As with stack, `subdirs` are relative to the archive's top-level directory
when it has just one.

### stack.yaml.lock

stack records the hashes of what it fetched in a `stack.yaml.lock` file (for
a `stackYaml` other than `stack.yaml`, the same name with `.lock` added).
When that file is in the project source (a lock your source filter leaves
out, such as an untracked one with `cleanGit`, is not read), haskell.nix uses
the `sha256` it records for:

* archive `extra-deps` that have no hash in the `stack.yaml` (or
  `sha256map`), and
* a resolver given as a URL (a custom snapshot), when `resolverSha256` is
  not set.

A hash given any of those other ways takes precedence over the lock.

These are pantry's hashes of the downloaded files, which Nix checks as it
fetches them.  Git `extra-deps` still need a `# nix-sha256` comment or a
`sha256map` entry: their lock entries give the commit and a pantry tree key,
which is not a hash Nix can use.  (stack locks a `github:` entry as an
archive of GitHub's tarball, but haskell.nix fetches it with git, so it too
needs one.)  The lock is read as stack writes it; one reformatted by another
tool (for instance with indented list items) may not be understood, and
haskell.nix warns when it finds no hashes in a lock that has URLs.  Lock entries are looked up by URL, so ones
for URLs the `stack.yaml` no longer names are ignored; a file that changed at
the same URL fails the hash check, as it does for stack.

## Avoiding modifying cabal.project and stack.yaml

In some cases we cannot modify the `cabal.project` or `stack.yaml` file to add
sha256 comments. As an alternative we can pass in a `sha256map`. For instance,
pandoc includes a `cabal.project` file on hackage which includes a
`source-repository-package` stanza for `pandoc-citeproc`:

```nix
{{#include source-repository-hashes/default.nix}}
```

In a `cabal.project`, a `sha256map` entry takes precedence over a `--sha256`
comment for the same repository, so it can also correct a wrong hash in a
`cabal.project` you cannot edit (a trace notes when the two differ).  In a
`stack.yaml` a `# nix-sha256:` comment still wins over `sha256map`.

## Private repositories

A `--sha256` (or `sha256map`) makes haskell.nix fetch the repository with
`fetchgit`, which runs inside the Nix build sandbox.  The sandbox has no
`ssh` and none of your keys, so it can only fetch public repositories.

A `source-repository-package` with an ssh location is fetched with
`builtins.fetchGit` instead, whether or not it has a `--sha256`.  That
runs at evaluation time as you, so it uses your ssh agent and
`~/.ssh/config`:

```
source-repository-package
  type: git
  location: git@github.com:my-org/my-private-repo.git
  tag: 0123456789abcdef0123456789abcdef01234567
```

The locations treated this way are `ssh://...`, `git+ssh://...`,
`ssh+git://...` (in any case) and git's scp-like `[user@]host:path`
(`host` may be a bracketed IPv6 address).  An scp-like location is
fetched as `ssh://[user@]host/path`, the way Nix itself reads
`user@host:path`: a relative `path` is taken from `/`, which is what
GitHub, GitLab and other forges expect.  For a path relative to your home
directory on your own server, write `host:~/path`.  Submodules are fetched
too, as `fetchgit` does.

`tag` can be a full commit hash, a tag name, a branch name or an
abbreviated commit hash; the last three are resolved by fetching all of the
repository's refs.  Use the full commit hash where you can: a name can move,
so the fetch is not reproducible; pure (flake) evaluation refuses anything
but a full hash; and Nix looks a name up again (over ssh, fetching all the
refs) once its cached answer is older than `tarball-ttl` (an hour by
default), so evaluation then needs the network again.

A `--sha256` is optional for these, since the commit hash already pins the
content.  If one is given it is checked (a wrong one fails with "NAR hash
mismatch"), and the source gets the same store path `fetchgit` would have
given it.  The hash is of the files as `nix-prefetch-git` checks them out;
`builtins.fetchGit` takes them straight from the repository, without the
checkout conversions a `.gitattributes` file can ask for (`eol`, `ident`,
`filter`), so for a repository that uses those the two differ and the
`--sha256` will not match.  Leave the `--sha256` out for such a repository.

Nix keeps what it has fetched in its own cache (`~/.cache/nix`), and
evaluating the project again uses that rather than ssh.  A copy that is
only in the Nix store, or in a binary cache, is not used: unlike
`fetchgit`'s fixed-output derivation, the source cannot be substituted,
so a machine without access to the repository (a CI runner without your
keys, for instance) cannot evaluate the project even if your binary cache
has the source.  Use `inputMap` there, as below.

Restricted evaluation (`restrict-eval`, as used by Hydra for non-flake
jobsets) refuses `builtins.fetchGit` of an ssh URL outright ("access to URI
... is forbidden in restricted mode"), even when the source is already in
the store.  There, for machines without access to the repository, and for
private https repositories, the repository has to come from somewhere Nix
can already read.  With flakes, add it as an input and pass it in
`inputMap`, keyed by the `location` from the `cabal.project` file.  Lock the input to the same commit as the `tag`
(haskell.nix checks this, and stops with "may not match" otherwise), or key
the entry by `"<location>/<tag>"` when `tag` is a name that points to the
locked commit:

```nix
inputs.my-private-repo = {
  url = "git+ssh://git@github.com/my-org/my-private-repo";
  flake = false;
};

# in the project arguments
inputMap = {
  "git@github.com:my-org/my-private-repo.git" = inputs.my-private-repo;
};
```

## Local no-index repositories (`file+noindex`)

A cabal `repository` can also be a directory of package tarballs
(`<package>-<version>.tar.gz`) with no index:

```cabal
repository my-local-packages
  url: file+noindex:///home/me/my-local-packages
```

The directory has to be in the Nix store to be read when haskell.nix plans
the project, so pass it in with `inputMap`, keyed by the `url` as written in
the `cabal.project` file:

```nix
inputMap = {
  "file+noindex:///home/me/my-local-packages" = ./my-local-packages;
};
```

haskell.nix plans with a copy of the directory that has its
`noindex.cache` already made (so `#shared-cache` makes no difference to the
plan), and builds each package from its tarball in the directory, fetched by
the hash cabal recorded in the plan.  For a repository declared in
`cabalProjectLocal`, the `cabal.project.local` that a `builderVersion = 2`
`shellFor` shell writes points at the directory with `#shared-cache`, so the
shell's `cabal` keeps its cache in its own `CABAL_DIR`.  A repository in
`cabal.project` itself is read by the shell's `cabal` as written, so there
its `url` has to name the directory on your machine.

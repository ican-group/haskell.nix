# Building packages with AIHC

[AIHC](https://github.com/ai-haskell-compiler/aihc) is a Haskell compiler
written by AI.  It is not GHC: it has its own dependency solver, its own
store of installed libraries and its own versions of the core libraries
(`aihc-base` and friends stand in for `base`), and it never runs `Setup.hs`
or cabal-install.  Use it to try a Cabal package with a second compiler,
or to work on AIHC itself.  For everything else GHC is still the compiler
to use.

haskell.nix builds an AIHC project from the `aihc.lock` file committed
with it, much like a cabal freeze file.  The lock lists, for each platform,
every core, Hackage and local package of the plan, with the hashes of the
Hackage releases.  So:

- Evaluation reads only the lock and the `.cabal` files of the local
  packages.  By default there is no import from derivation and no Hackage
  index.
- Each core and Hackage package in the lock is a derivation of its own, and
  every Hackage download is a fixed-output fetch.  aihc runs with
  `--locked --offline` in the sandbox, and a change to the lock rebuilds
  only the packages that changed.

## Supported platforms

aihc generates native code for `aarch64-darwin` and `x86_64-linux` (glibc)
only.  AIHC projects do not cross compile, so there is no `projectCross`,
and musl and static builds (including musl on an `x86_64-linux` build
machine) are not supported either.  The lock can still have plans for other
platforms (see `lockTargets` below).

## A project

Pass `compiler-nix-name = "aihc"` to `project'` (or `project`).  haskell.nix
then calls `aihcProject'` in place of `cabalProject'`:

```nix
{
  description = "My AIHC project";

  inputs.haskellNix.url = "github:ican-group/haskell.nix";
  inputs.nixpkgs.follows = "haskellNix/nixpkgs-unstable";
  inputs.flake-utils.url = "github:numtide/flake-utils";

  outputs = { self, nixpkgs, flake-utils, haskellNix }:
    flake-utils.lib.eachSystem [ "x86_64-linux" "aarch64-darwin" ] (system:
      let
        pkgs = import nixpkgs {
          inherit system;
          overlays = [ haskellNix.overlay ];
          inherit (haskellNix) config;
        };
        project = pkgs.haskell-nix.project' {
          compiler-nix-name = "aihc";
          src = ./.;
        };
      in project.flake {});
}
```

The flake outputs use the usual names:

```shell
nix build .#mypackage:exe:mypackage   # an executable
nix build .#mypackage:lib:mypackage   # the library (an aihc store entry, only of use to aihc)
nix flake check                       # runs the test suites
nix develop                           # a shell with aihc (see below)
nix run .#aihc-lock-update            # plans aihc.lock again (see below)
```

Outside a flake the project has `hsPkgs.<pkg>.components.{library,exes,tests}`,
`hsPkgs.<pkg>.checks`, `checks`, `shell`, `shellFor` and `appendModule`, as
a cabal project does:

```nix
(pkgs.haskell-nix.project' {
  compiler-nix-name = "aihc";
  src = ./.;
}).hsPkgs.mypackage.components.exes.mypackage
```

Options that only mean something to cabal or Stack (`index-state`,
`cabalProjectLocal`, `modules` and so on) are rejected, all of them in one
error.  The options AIHC projects do take, beyond `name`, `src`, `evalSrc`,
`evalSystem`, `shell` and `flake`, are:

| Option | Default | Description |
|--------|---------|-------------|
| `lockFile` | `"${evalSrc}/aihc.lock"` | The lock to build with. |
| `aihc` | `haskell-nix.aihc-bin` | The aihc to build with. |
| `aihcFromSource` | `false` | Use aihc built from source by GHC. |
| `buildToolsFromSource` | `false` | Build happy, alex and hsc2hs with haskell.nix, not take them from nixpkgs. |
| `buildFlags` | `[ "-O1" ]` | aihc options for every package build. |
| `localBuildFlags` | `[]` | aihc options for the project's own packages only (such as `-Wall`); changing them does not rebuild the dependencies. |
| `systemLibraries` | `[]` | C libraries the packages link (such as `pkgs.zlib`). |
| `buildTools` | `{}` | Overrides for `happy`, `alex` and `hsc2hs`; `null` leaves a tool out. |
| `packageDirs` | `{}` | The directory of each local package that haskell.nix cannot find itself. |
| `lockTargets` | `[ "apple-arm64" "linux-amd64" ]` | The aihc targets the update app plans. |

haskell.nix looks for the `.cabal` file of each local package of the lock
in `src` itself, in a directory named after the package, and in the plain
directories of the `packages:` field of `cabal.project`.  Set `packageDirs`
for any other layout:

```nix
packageDirs = { my-lib = "libs/my-lib"; };
```

## The lock

The lock is `aihc.lock` at the top of `src`.  Make it, or plan it again
after changing a `build-depends`, with the project's update app, then
commit it:

```shell
nix run .#aihc-lock-update
git add aihc.lock
```

Outside a flake the app is the `aihcLock.update` attribute of the project.
It runs `aihc plan . --update --target <target>` in the current directory
for each of `lockTargets` (and the targets of `crossPlatforms`), so one run
from any machine writes the plans for both `aarch64-darwin` and
`x86_64-linux`.  It downloads the Hackage metadata it needs and builds
nothing.  A first argument other than `.` plans that directory instead,
and any other arguments are passed to `aihc plan`.

Some things to know about aihc 1.4.1's planner:

- `--update` keeps the entries the lock already has.  To plan from scratch
  (for instance when a haskell.nix update brings a new aihc), delete
  `aihc.lock` first.
- For a package that depends only on core libraries, `aihc plan` prints the
  plan but writes no lock.  haskell.nix needs one all the same, so write
  the printed plan to `aihc.lock` yourself; `test/aihc/hello/aihc.lock` is
  such a lock.

A lock with no plan for the platform being built fails at evaluation, with
a message that says how to update it.

The lock can live somewhere else:

```nix
pkgs.haskell-nix.project' {
  compiler-nix-name = "aihc";
  src = ./.;
  lockFile = ./locks/aihc.lock;
}
```

haskell.nix puts `lockFile` in its copy of the source as `aihc.lock` for
each build, so `src` does not need a lock of its own.  The update app,
though, writes `aihc.lock` in the project directory it plans; move it to
`lockFile` afterwards.

## The shell

`nix develop` (or the project's `shell`) gives aihc, clang, happy, alex and
hsc2hs, and an aihc store with every dependency in the lock, built with
`buildFlags`.  So, offline:

```shell
aihc build . -O1 --locked --offline
```

builds only the project's own packages.  An `aihc build` with options other
than `buildFlags` builds its own copies of the dependencies.  The store is
in `$AIHC_CACHE_HOME`, by default `.aihc-shell` in the directory the shell
starts in; add it to `.gitignore`.  The `shell` option of an AIHC project
takes only `name`, `buildInputs`, `nativeBuildInputs` and `shellHook`.

## Prebuilt or from source

By default a project uses `haskell-nix.aihc-bin`, the prebuilt aihc release
from GitHub.  It needs no GHC and no import from derivation.

`haskell-nix.aihc` is the same aihc version built from source by GHC 9.12,
from aihc's `cabal.project.ghc-compat`, with the core libraries embedded.
To build a project with it:

```nix
pkgs.haskell-nix.project' {
  compiler-nix-name = "aihc";
  src = ./.;
  aihcFromSource = true;
}
```

That aihc is a cabal project, so evaluation then needs import from
derivation (and so does `buildToolsFromSource = true`).
`haskell-nix.aihcFromSource` takes a `compiler-nix-name` (default
`"ghc912"`) to build aihc with another GHC; pass the result as the
project's `aihc` to use it.  Store entries carry the identity of the aihc
that built them, so a different aihc rebuilds every package.

## Lower-level builders

- `haskell-nix.aihcPackage { src = ./.; }` builds the executables of the
  Cabal package in `src` with its `aihc.lock`, without a project.  It also
  takes `name`, `lockFile`, `input` (the package directory, main module or
  project target to give aihc), `executables` (the ones to build; all of
  them by default), and the builder options of `lib/aihc.nix`
  (`aihc`, `buildFlags`, `systemLibraries`, `happy`, ...).
- `haskell-nix.aihc-core-libs` is an aihc store with just the core
  libraries.

## A worked example

[`test/aihc`](https://github.com/ican-group/haskell.nix/tree/master/test/aihc)
in the haskell.nix repository has three small projects:

- `hello`, a hello world that uses only core libraries;
- `deps`, an executable that uses `containers` and `mtl` from Hackage;
- `lib-test`, a library, an executable and a test suite.

Its `default.nix` builds them, builds `hello` with a `lockFile` outside
`src` and with aihc built from source, runs `aihc build` in the shell, and
checks the evaluation errors for a lock without a plan for the platform,
a lock whose Hackage entry depends on a local package, a cabal project
option and cross compilation.

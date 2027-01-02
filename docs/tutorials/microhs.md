# Building with MicroHs

[MicroHs](https://github.com/augustss/MicroHs) is a small Haskell compiler.
It translates Haskell to combinators that a small C runtime executes, and
the compiler ships as generated C, so a C compiler is all it takes to build
it.  It implements Haskell 2010 plus many GHC extensions, but not
everything GHC does, and many Hackage packages do not build with it.

haskell.nix builds MicroHs without any GHC, and Haskell projects with it
in two ways:

* A `cabalProject'` with `compiler-nix-name = "mhs"`.  cabal plans it and
  haskell.nix builds it, as with GHC.  See [Projects](#projects).
* `microhsPackage`, which builds one Cabal package with MicroCabal (`mcabal`).
  There is no plan and no solver, so you list the package's dependencies by
  hand.  See [Cabal packages](#cabal-packages).

Everything described here is native only.  Under a cross nixpkgs the
functions throw an error that names
`pkgs.buildPackages.haskell-nix.<name>` instead.

## The compiler

`pkgs.haskell-nix.microhs` is MicroHs 0.18.8.0.  It provides `mhs` (the
compiler), `mcabal`, `mhs-lsp` (a language server), `cpphs` and the `base`
package:

```bash
nix shell github:ican-group/haskell.nix#legacyPackages.x86_64-linux.haskell-nix.microhs
mhs Hello.hs -ohello
./hello
```

In a derivation, add it to `nativeBuildInputs`.  `mhs` keeps a compilation
cache under `$HOME`, so point `HOME` somewhere writable:

```nix
pkgs.stdenv.mkDerivation {
  name = "hello";
  src = ./.;
  nativeBuildInputs = [ pkgs.haskell-nix.microhs ];
  buildPhase = ''
    export HOME=$TMPDIR
    mhs Hello.hs -ohello
  '';
  installPhase = "install -D hello $out/bin/hello";
}
```

### `-XNoImplicitPrelude`

`mhs -XNoImplicitPrelude` leaves out the implicit `import Prelude`.
haskell.nix patches MicroHs so that the flag applies to every module it
compiles from source, as GHC does, and not only to the modules named on the
command line.  The modules of MicroHs's own library keep the implicit
Prelude.  `-XNoImplicitPrelude` in a `{-# LANGUAGE #-}` pragma is still
ignored, as it is upstream.

## Projects

Set `compiler-nix-name = "mhs"` in a `cabalProject'`:

```nix
pkgs.haskell-nix.cabalProject' {
  src = ./.;
  compiler-nix-name = "mhs";
}
```

The result is a normal haskell.nix project: components are in
`hsPkgs.<package>.components`.

**Planning.** cabal plans the project with its solver, as it would with
`cabal build --mhs -w mhs`.  haskell.nix uses the stable-haskell fork of
cabal for this, because it has MicroHs support (haskell/cabal#11392).  The
libraries that come with mhs (base, array, bytestring, deepseq, directory,
hashable, integer-logarithms, process, stm and text) are already
installed.  mhs registers its `base` as version 4.19.1.0.  Everything else
comes from Hackage.  In `.cabal` conditionals `impl(mhs)` is true and
`impl(ghc)` is false, both for the solver and for haskell.nix.

**Building.** Both builders work:

* With `builderVersion = 1`, each component is built by running the
  package's `Setup` with `--mhs`, linked against the fork's Cabal.  It builds
  against a package database of the libraries the component depends on.
* With `builderVersion = 2` (the default), each unit is built by
  `cabal v2-build --mhs` in its own slice, as with GHC.

Limitations:

* Only `build-type: Simple` packages can be built.  MicroHs cannot compile
  a `Setup.hs`.
* There is no profiling, no shared libraries, no Haddock and no coverage.
* Projects are native only, as for the rest of MicroHs.

## Cabal packages

`pkgs.haskell-nix.microhsPackage` builds and installs one Cabal package with
`mcabal install`:

```nix
let
  inherit (pkgs.haskell-nix) microhsPackage microhsHackagePackage microhsHackage;

  # From Hackage, at a version hackage.nix knows.
  split = microhsHackagePackage {
    name = "split";
    version = "0.2.5";
  };

in microhsPackage {
  src = ./.;
  pname = "my-package";
  version = "0.1.0.0";
  depends = [ microhsHackage.ghc-compat split ];
}
```

The result has the package's executables in `bin` and its library under
`mhs-<version>/packages`.

The arguments are:

| Argument     | Default                  | Description |
|--------------|--------------------------|-------------|
| `src`        |                          | The directory with the package's `.cabal` file. |
| `pname`, `version` |                    | Used for the derivation name, as `name`. |
| `depends`    | `[ microhs.ghc-compat ]` | The `microhsPackage`s the package needs.  Their own dependencies are added automatically.  When you set it, include `ghc-compat`, which `mcabal` makes every package depend on. |
| `flags`      | `[]`                     | Cabal flags, such as `[ "-foo" "bar" ]`. |
| `mhsOptions` | `[]`                     | Extra `mhs` options for every module (`mcabal --options=`). |
| `microhs`    | `haskell-nix.microhs`    | The MicroHs to build with. |

A package's `mhs-options` field in the `.cabal` file works too.
With `mhs-options: -XNoImplicitPrelude`, every module of the package goes
without the implicit Prelude, other-modules included.

`microhsHackagePackage { name, version, depends ? ..., ... }` is
`microhsPackage` with `src` fetched from Hackage, using the sha256 that
hackage.nix records.  `microhsHackage.ghc-compat` is the `ghc-compat` package
built with `haskell-nix.microhs`.

Packages built with different MicroHs versions or builds cannot be mixed.
Each MicroHs has its own `ghc-compat` as `passthru.ghc-compat`, and
`microhsPackage` refuses a dependency built with another MicroHs.

To compile a program against packages outside `mcabal`, pass
`mhs -a` the package's `passthru.mhsPackagePath`.  That lists the package
directories of the package and everything it depends on:

```nix
buildPhase = ''
  export HOME=$TMPDIR
  mhs -a${myPackage.mhsPackagePath} Main.hs -omain
'';
```

## Other MicroHs versions and patches

`pkgs.haskell-nix.mkMicroHs` builds another MicroHs source or patch series
the same way:

```nix
pkgs.haskell-nix.mkMicroHs {
  src = pkgs.fetchFromGitHub {
    owner = "augustss";
    repo = "MicroHs";
    rev = "...";
    fetchSubmodules = true;   # for the cpphs sources
    hash = "...";
  };
  version = "0.18.8.0";       # must match what `mhs --numeric-version` says
  patches = [ ./my-change.patch ];
  # The MicroCabal sources to build mcabal from.  Optional: when left out,
  # the mcabal the source ships as generated C is used.
  microcabalSrc = ...;
}
```

The build needs no GHC:
1. The shipped `generated/mhs.c` builds a first `mhs`.
2. That `mhs` compiles the patched compiler twice, and upstream's
   `make bootstrap` checks that the two results are identical.
3. The resulting compiler rebuilds `base`, `mhs-lsp`, `tester`, the installer
   and, when their sources are there, `cpphs` and `mcabal`.

So patches to the Haskell sources take effect in every program it installs,
and nobody has to regenerate and commit `generated/mhs.c`.  `doCheck`
(default `true`) also runs the checks that come with the source.

## Examples

[`test/microhs`](https://github.com/ican-group/haskell.nix/tree/master/test/microhs)
has these examples:

* a program;
* a library and executable package that depends on `split` from Hackage,
  built both with `microhsPackage` and as a `compiler-nix-name = "mhs"`
  project;
* a package with `mhs-options: -XNoImplicitPrelude`.

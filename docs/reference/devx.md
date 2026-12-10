# devx shells

The devx shells are ready-made Haskell development shells for CI. Each
shell has a GHC and `cabal`, plus the C libraries Haskell packages most
often need. Depending on the variant, it can also have:

* HLS and hlint;
* the IOG libraries and tools;
* a static (musl) or JavaScript toolchain.

haskell.nix builds them on Hydra (the `devx` jobs), and
`.github/workflows/devx.yml` publishes them to
[`ghcr.io/ican-group/devx`](https://github.com/orgs/ican-group/packages/container/package/devx).
A GitHub Actions job installs one with the `devx` action, which needs no
Nix evaluation and no binary cache:

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    defaults:
      run:
        shell: devx {0}
    steps:
      - uses: actions/checkout@v4
      - uses: ican-group/haskell.nix/.github/actions/devx@master
        with:
          compiler: ghc912
          iog: true
      - run: cabal update
      - run: cabal build all
```

Each step with `shell: devx {0}` runs in the shell. As with GitHub's
`bash`, a step stops at its first failing command.

## Shells

Shell names have the form `<compiler>[-static|-js][-tools][-iog]`.

| Part | Meaning |
|---|---|
| `<compiler>` | `ghc96`, `ghc98`, `ghc910`, `ghc912`, `ghc914` (GHC 9.14.2), or `ghc914-sh` (the stable-haskell GHC 9.14). |
| `-static` | `cabal` builds fully static executables with musl (x86_64-linux only). |
| `-js` | `cabal` builds with the GHC JavaScript backend; programs run with `node`. |
| `-tools` | Adds `haskell-language-server` and `hlint`. |
| `-iog` | Adds the IOG libraries and tools (below). |

Which combinations exist:

* `-tools` is for native shells only, and only where HLS or hlint
  supports the compiler. That rules out `ghc914` and `ghc914-sh` for
  now: HLS doesn't support GHC 9.14.2 yet, and hlint stops at 9.12.
* There are no `-js` shells for `ghc910` or `ghc914-sh`, and no `-js-iog`
  shells.
* `ghc914-sh` has native shells only.

On aarch64-linux (GitHub's `ubuntu-24.04-arm` runners) there are, for
now, only native shells of `ghc914` and `ghc914-sh`.

That gives 34 shells on x86_64-linux, 24 on aarch64-darwin and 4 on
aarch64-linux. The
catalogue (the `devx.catalogue` Hydra job) lists them.

The `-iog` shells have:
* libraries: `libblst`, `libsodium` (the VRF fork), `secp256k1`, `lmdb`
  and `snappy`; on Linux also `liburing` and, except for static shells,
  systemd's libraries;
* tools: `cbor-diag`, `cddl`, `gh`, `icu`, `jq`, `protobuf` and `yq`.

The shells' GHCs have no profiling libraries or documentation (each is the
GHC's `.small` output where it has one). So `cabal --enable-profiling` and
`-prof` fail in them. Use a haskell.nix project for profiling builds.

Inside a shell, `DEVX_GHC`, `DEVX_TARGET`, `DEVX_IOG` and `DEVX_TOOLS` say
what it is. The shell sets `CABAL_DIR` to `~/.cabal-devx`; a cross shell
uses `~/.cabal-devx-static` or `~/.cabal-devx-js`. In a cross shell,
`cabal` passes the target's compiler and tools, so a plain `cabal build`
works. The compiler itself is `$DEVX_GHC`, e.g.
`x86_64-unknown-linux-musl-ghc`.

## Action inputs

| Input | Default | Meaning |
|---|---|---|
| `compiler` | `ghc912` | The compiler (above). |
| `target` | (empty) | Empty for native executables, or `static` or `js`. |
| `tools` | `false` | `true` for a `-tools` shell. |
| `iog` | `false` | `true` for an `-iog` shell. |
| `version` | (empty) | Empty for the latest tested shell. Otherwise the first 12 characters of the haskell.nix commit whose shell to use. |
| `platform` | the runner's | The Nix system (`x86_64-linux`, `aarch64-darwin` or `aarch64-linux`). |
| `install-nix` | `true` | Set to `false` if the job has already installed Nix. The importing user must be a trusted Nix user. |
| `token` | (empty) | Only needed if the package is private. |

The action's `tag` output is the tag it installed, e.g.
`x86_64-linux.ghc912-iog`.

## How the shells are published

A shell is made of layers. Each layer is a `nix-store --export` of some
store paths, compressed with zstd. Shells share layers:

| Layer | What it holds | How many |
|---|---|---|
| `base` | The C toolchain and libraries, and `cabal` | one per system |
| `iog`, `iog-static` | The IOG libraries and tools | one each per system |
| `target-static`, `target-js` | The musl or emscripten toolchain | one each per system |
| `ghc-<compiler>[-static\|-js]` | The GHC | one per GHC |
| `tools-<compiler>` | HLS and hlint, built with that GHC | one per GHC |
| `env` | The shell's `devx` script | one per shell |

The action downloads only the layers that aren't already in the Nix store.
So after one shell, another shell with the same GHC needs only a few
megabytes.

For each master commit, once Hydra has built it, the workflow does the
following:
1. It pushes the layers that are new, and each shell as an OCI manifest
   tagged `<system>.<shell>-<commit12>`.
2. It tests the shells on GitHub runners, using the action and
   `devx/test/run.sh`.
3. Only then does it move each mutable `<system>.<shell>` tag forward.

A weekly cleanup (`.github/workflows/devx-cleanup.yml`) deletes the shells
of all but the 10 most recent commits, and the layers that only those
shells used.

## Using a shell with Nix

The shells are also flake outputs:

```bash
nix develop github:ican-group/haskell.nix#devx.x86_64-linux.shells.ghc912-iog
```

This evaluates haskell.nix and fetches the shell from the Hydra cache,
rather than from the registry.

## Differences from github:input-output-hk/devx

The shells replace the ones built in the
[devx](https://github.com/ican-group/devx) repository. The differences:

* The action is `ican-group/haskell.nix/.github/actions/devx`. Its inputs
  are `compiler`, `target`, `tools` and `iog`, not a shell name.
* HLS and hlint are no longer in every shell. Ask for them with
  `tools: true`. The old shells without them (`-minimal`) are now the
  default.
* There are no devcontainer images.
* The GHCs have no profiling libraries.
* There are no x86_64-darwin shells, and aarch64-linux has only
  `ghc914` and `ghc914-sh` shells so far.

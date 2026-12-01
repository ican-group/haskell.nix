## Installing `nix-tools`

To build the latest `nix-tools` from source and store the result at `./nt`,
run:

```shell
nix build -f https://github.com/ican-group/haskell.nix/archive/master.tar.gz pkgs.haskell-nix.nix-tools --out-link nt
```

If you would like to then install `nix-tools` into your profile, run an install
command:

```shell
nix-env -i ./nt
nix profile install ./nt
```

Note that haskell.nix itself does not use this build to make plans: it uses
the prebuilt static `nix-tools` releases pinned in `nix-tools-static.nix` (and,
for `builderVersion = 2` and stable-haskell projects, the `nix-tools-sh` ones
in `nix-tools-static-sh.nix`).

## Optional: Building from a local checkout

The `nix-tools` source is in the `nix-tools` directory of the [Haskell.nix][]
repository.  To work on it, or to read the source to understand something the
documentation doesn't cover, build it from a checkout:

```shell
git clone https://github.com/ican-group/haskell.nix
cd haskell.nix
nix build -f . pkgs.haskell-nix.nix-tools --out-link nt
```

[haskell.nix]: https://github.com/ican-group/haskell.nix

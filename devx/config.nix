# What the devx shells cover.  `compilers` must be compilers ci.nix builds
# (and so Hydra caches) for every system and target listed: the shells reuse
# CI's own GHC derivations.
{
  compilers = [ "ghc96" "ghc98" "ghc910" "ghc912" "ghc914" "ghc914-sh" ];
  systems = [ "x86_64-linux" "aarch64-darwin" ];
  # Cross targets per system (ci.nix's `musl64` and `ghcjs`): `static`
  # shells build fully static Linux executables with musl.
  targets = {
    x86_64-linux = [ "native" "static" "js" ];
    aarch64-darwin = [ "native" "js" ];
  };
  # The env layer only holds the `devx` script and per-shell wrappers; a big
  # one means a root is missing from a shared layer (see layers.nix).
  maxEnvLayerNarSize = 20 * 1024 * 1024;
}

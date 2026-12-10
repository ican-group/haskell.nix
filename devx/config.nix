# What the devx shells cover.  Where ci.nix builds a compiler for a system
# and target, the shells reuse CI's own GHC derivations (so Hydra has them
# already).
{
  compilers = [ "ghc96" "ghc98" "ghc910" "ghc912" "ghc914" "ghc914-sh" ];
  # Systems with fewer compilers.  ci.nix builds nothing for aarch64-linux
  # (it is not one of the flake's systems), so its GHCs are built for devx
  # alone: only the newest for now.
  compilersFor = {
    aarch64-linux = [ "ghc914" "ghc914-sh" ];
  };
  # Systems the flake has no other Hydra jobs for get `hydraJobs.<system>.devx`
  # alone (flake.nix).
  systems = [ "x86_64-linux" "aarch64-darwin" "aarch64-linux" ];
  # Cross targets per system (ci.nix's `musl64` and `ghcjs`): `static`
  # shells build fully static Linux executables with musl.
  targets = {
    x86_64-linux = [ "native" "static" "js" ];
    aarch64-darwin = [ "native" "js" ];
    aarch64-linux = [ "native" ];
  };
  # The env layer only holds the `devx` script and per-shell wrappers; a big
  # one means a root is missing from a shared layer (see layers.nix).
  maxEnvLayerNarSize = 20 * 1024 * 1024;
}

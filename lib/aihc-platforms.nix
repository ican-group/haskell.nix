# The aihc targets and their `aihc.lock` platform keys.
#
# aihc writes one plan per platform into its lock, keyed `<os>-<arch>` with
# Cabal's names (`platformKey` in aihc's Aihc.PackagePlan.Lock), and selects
# the platform with `--target`.  Only the native code targets are here: they
# are the ones haskell.nix builds packages for.
{ lib }:
let
  targets = {
    apple-arm64 = { target = "apple-arm64"; lockPlatform = "osx-aarch64"; };
    linux-amd64 = { target = "linux-amd64"; lockPlatform = "linux-x86_64"; };
  };
in {
  inherit targets;

  # The target of a nixpkgs platform, or null when aihc has none.
  forPlatformOrNull = platform:
    if platform.isDarwin && platform.isAarch64 then targets.apple-arm64
    else if platform.isLinux && platform.isx86_64 && !platform.isMusl then targets.linux-amd64
    else null;

  forPlatform = platform:
    let t = (import ./aihc-platforms.nix { inherit lib; }).forPlatformOrNull platform;
    in if t != null then t
      else throw "aihc: no aihc target for ${platform.config}; aihc generates native code for aarch64-darwin (apple-arm64) and x86_64-linux (linux-amd64) only";

  forTarget = target: targets.${target}
    or (throw "aihc: unknown aihc target ${target}; the known targets are ${lib.concatStringsSep ", " (builtins.attrNames targets)}");
}

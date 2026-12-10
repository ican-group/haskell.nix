# The libraries and tools of the `-iog` shells, from ican-group/devx's
# iog-libs.nix.  One layer per system (and one more for the static, musl,
# libraries), shared by every compiler.
#
# `pkgs` is the package set the libraries are for: the native one, or the
# musl one of the `static` shells.  The tools are always the build
# machine's.  The crypto libraries come from iohk-nix's `crypto` overlay (a
# lazy input, see lazy-inputs/iohk-nix), applied to a copy of the package set
# so that the package set the compilers come from is not changed.
{ pkgs }:
let
  inherit (pkgs) lib;
  iohk-nix = pkgs.haskell-nix.sources.iohk-nix;
  p = pkgs.extend iohk-nix.overlays.crypto;
  musl = p.stdenv.hostPlatform.isMusl;
  # Without iohk-nix's separate `debug` output (the shells don't use it): on
  # the Apple builders' Linux VMs, the only aarch64-linux builders Hydra has,
  # patchShebangs cannot rewrite the sources it copies there (zw3rk/infra#42).
  libsodium-vrf = p.libsodium-vrf.overrideAttrs { separateDebugInfo = false; };
in {
  # Linked into Cardano components.  For musl they must have static
  # archives (snappy only builds them when asked); systemd does not support
  # musl.
  libraries = map lib.getDev ([
    p.libblst
    libsodium-vrf
    p.secp256k1
    p.lmdb
    (if musl then p.snappy.override { static = true; } else p.snappy)
  ] ++ lib.optionals p.stdenv.hostPlatform.isLinux [
    p.liburing
  ] ++ lib.optionals (p.stdenv.hostPlatform.isLinux && !musl) [
    p.systemdLibs
  ]);

  # Not linked: for scripts and CI steps.
  tools = with p.buildPackages; [ cbor-diag cddl gh icu jq protobuf yq-go ];
}

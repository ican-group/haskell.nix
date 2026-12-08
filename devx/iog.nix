# The libraries and tools of the `-iog` shells, from ican-group/devx's
# iog-libs.nix.  One layer per system, shared by every compiler.
#
# The crypto libraries come from iohk-nix's `crypto` overlay (a lazy input,
# see lazy-inputs/iohk-nix), applied to a copy of the package set so that the
# package set the compilers come from is not changed.
{ pkgs }:
let
  inherit (pkgs) lib;
  iohk-nix = pkgs.haskell-nix.sources.iohk-nix;
  p = pkgs.extend iohk-nix.overlays.crypto;
in rec {
  # Linked into Cardano components.
  libraries = [
    p.libblst
    p.libsodium-vrf
    p.secp256k1
    p.lmdb
    p.snappy
  ] ++ lib.optionals p.stdenv.hostPlatform.isLinux [
    p.liburing
    p.systemdLibs
  ];

  # Not linked: for scripts and CI steps.
  tools = with p; [ cbor-diag cddl gh icu jq protobuf yq-go ];

  # What the shell's buildInputs get: the libraries' dev outputs (headers and
  # pkg-config files, which refer to the libraries) and the tools.
  buildInputs = map lib.getDev libraries ++ tools;
}

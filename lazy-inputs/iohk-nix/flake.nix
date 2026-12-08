{
  description = "Lazy Input for Haskell.nix";

  inputs = {
    # Only the devx shells use it, for the crypto libraries Cardano needs
    # (libblst, libsodium-vrf, secp256k1; see devx/iog.nix).  Pinned to the
    # revision ican-group/devx used, so the libraries are the same.
    iohk-nix.url = "github:input-output-hk/iohk-nix/a704b93ea51ee1a8a7e456659e0b28ddba280a95";
  };

  outputs = inputs: inputs;
}

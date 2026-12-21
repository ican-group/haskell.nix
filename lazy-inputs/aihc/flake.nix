{
  description = "Lazy Input for Haskell.nix";

  inputs = {
    aihc = {
      flake = false;
      # The AIHC (AI written Haskell compiler) v1.0.2 release.  Keep this in
      # step with the `aihc-bin` release pinned in overlays/aihc.nix.
      url = "github:ai-haskell-compiler/aihc/v1.0.2";
    };
  };

  outputs = inputs: inputs;
}

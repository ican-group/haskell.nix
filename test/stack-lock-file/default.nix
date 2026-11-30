# A stack project whose archive `extra-deps` and remote resolver carry no
# hashes in the stack.yaml (and no `sha256map` or `resolverSha256` here):
# haskell.nix takes them from stack.yaml.lock (lib/stack-lock.nix).  Under
# pure evaluation (Hydra) neither would work without a hash.  Like
# ../stack-archive-extra-deps, it plans with nix-tools built from
# ../../nix-tools until haskell.nix pins a release with archive support.
{ lib, stdenv, stackProject', testSrc, compiler-nix-name, evalPackages, evalSystem }:

let
  src = testSrc "stack-lock-file";
  nix-tools = evalPackages.symlinkJoin {
    name = "nix-tools-from-source";
    paths = with (evalPackages.haskell-nix.nix-tools-set {}).exes; [ stack-repos stack-to-nix cabal-name ];
  };
  project = stackProject' {
    inherit src nix-tools evalSystem;
  };
  packages = project.hsPkgs;

  inherit (evalPackages.haskell-nix) haskellLib;
  lockHashes = haskellLib.stackLockHashes { inherit src; };
  resolver = haskellLib.fetchResolver { inherit src; };

  archives = map (p: "https://hackage.haskell.org/package/${p}/${p}.tar.gz")
    [ "acme-missiles-0.3" "acme-dont-1.2" "acme-box-0.0.0.0" ];

in
  # The lock was read: the resolver is fetched with its hash, and the three
  # archives (one of each form: `archive:`, `url:` and a bare URL) have
  # theirs.  (Without them, pure evaluation fails, but an impure one would
  # fetch the archives with `builtins.fetchTarball` and still pass.)
  assert lib.assertMsg (resolver.fetchedResolver != null)
    "stack-lock-file: the resolver's hash was not taken from stack.yaml.lock";
  assert lib.assertMsg (lib.all (url: lockHashes ? ${url}) archives)
    "stack-lock-file: stack.yaml.lock has no hash for some of ${toString archives}";
  assert lib.assertMsg (lockHashes.${builtins.head archives}
      == "e563d8b524017a06b32768c4db8eff1f822f3fb22a90320b7e414402647b735b")
    "stack-lock-file: wrong hash read from stack.yaml.lock";
lib.recurseIntoAttrs {
  meta.disabled = compiler-nix-name != "ghc984" || stdenv.hostPlatform.isGhcjs;
  ifdInputs = {
    inherit (project) stack-nix;
  };
  inherit (packages.stack-lock-file.components) library;
}

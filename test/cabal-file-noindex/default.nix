# A `repository` with a `file+noindex:` URL (#2296): a directory of package
# tarballs that cabal reads without an index.  `noidx-dep` is not a project
# package; it is only available as `noidx-dep-0.1.0.0.tar.gz` in that
# directory, which the test's `inputMap` provides for the repository's URL.
{ stdenv, lib, cabalProject', haskellLib, testSrc, compiler-nix-name, evalPackages, evalSystem, buildPackages, testInputMap }:

with lib;

let
  url = "file+noindex:///haskell-nix-test/local-noidx-repo";

  # The repository: just the sdist-shaped tarball, made reproducibly.
  localRepo = evalPackages.runCommand "local-noidx-repo" {
    nativeBuildInputs = [ evalPackages.gnutar evalPackages.gzip ];
  } ''
    mkdir -p $out
    cp -r ${./noidx-dep} noidx-dep-0.1.0.0
    tar --format=ustar --sort=name --mtime=@946684800 \
        --owner=0 --group=0 --numeric-owner \
        -cf - noidx-dep-0.1.0.0 | gzip -n -9 > $out/noidx-dep-0.1.0.0.tar.gz
  '';

  # Not `testCabalProjectLocal`: its `active-repositories` would hide the
  # repository, and nothing here needs head.hackage or the ghcjs overlay
  # (the packages only depend on `base`).
  project = cabalProject' {
    inherit compiler-nix-name evalSystem;
    src = testSrc "cabal-file-noindex";
    inputMap = testInputMap // { ${url} = localRepo; };
  };
  projectV2 = project.appendModule { builderVersion = 2; };

  # The executable's output is compared without `\r`: a Windows executable
  # ends its lines with `\r\n`.
  check = name: p: stdenv.mkDerivation {
    name = "cabal-file-noindex-${name}-test";
    buildCommand = ''
      # The plan names the repository rather than recording the store path
      # of the copy planning used, so a materialized plan does not depend on
      # that copy.
      printf "checking plan.json names the repository... " >& 2
      grep -q '"path":"haskell-nix-noindex-repo:local-noidx"' ${p.plan-nix}/plan.json
      if grep -rqE -- '-local-noidx([^-]|$)' ${p.plan-nix}; then
        echo "the plan records the repository copy's store path" >& 2
        exit 1
      fi
      echo PASS >& 2

      printf "checking the executable's output... " >& 2
      out_text=$(tr -d '\r' < ${haskellLib.check p.hsPkgs.consumer.components.exes.consumer}/test-stdout)
      [ "$out_text" = "hello from a file+noindex repository" ] || {
        echo "unexpected output: $out_text" >& 2
        exit 1
      }
      echo PASS >& 2
      touch $out
    '';
    meta.platforms = platforms.all;
  };
in recurseIntoAttrs {
  ifdInputs = {
    inherit (project) plan-nix;
    plan-nix-v2 = projectV2.plan-nix;
  };
  run = check "v1" project;
  run-v2 = check "v2" projectV2;
}

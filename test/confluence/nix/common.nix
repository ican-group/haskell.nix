# Jobs every target gets: the self-test, compared with the golden output.
{ stdenv, lib, haskellLib, project, expected, ... }:

let
  selftest = project.hsPkgs.confluence.components.exes.confluence-selftest;
in {
  build-selftest = selftest;

  run-selftest = stdenv.mkDerivation {
    name = "confluence-selftest-run";
    buildCommand = ''
      # A Windows executable ends its lines with `\r\n`.
      tr -d '\r' < ${haskellLib.check selftest}/test-stdout > actual
      diff -u ${expected} actual
      touch $out
    '';
    meta.platforms = lib.platforms.all;
  };
}

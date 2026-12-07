# The Hydra job for one devx shell.  It
#   * tests the shell: runs test/run.sh in it, offline;
#   * splits the shell's closure into its layers (compute-layers.py) and
#     writes them to index.json, a Hydra build product the publishing
#     workflow (.github/workflows/devx.yml) reads.
# index.json lists every path of the shell, so this derivation refers to the
# whole shell: realising it fetches everything a publish needs.
{ pkgs, name, compiler-nix-name, layers, env, iog, forbidden, maxEnvLayerNarSize }:
let
  inherit (pkgs) lib;
in pkgs.runCommand "devx-${name}" {
  __structuredAttrs = true;
  nativeBuildInputs = [ pkgs.buildPackages.python3 ];
  exportReferencesGraph = lib.listToAttrs
    (map (l: lib.nameValuePair "graph-${l.name}" [ l.marker ]) layers)
    // { graph-env = [ env ]; };
  layers = map (l: { inherit (l) name parents; marker = "${l.marker}"; }) layers;
  envScript = "${env}";
  meta_ = {
    inherit (pkgs.stdenv.hostPlatform) system;
    shell = name;
    compiler = compiler-nix-name;
  };
  limits = { inherit maxEnvLayerNarSize; forbidden = map toString forbidden; };
} ''
  # The shell's own setup.sh must not see this derivation's structured
  # attributes (it would source them instead of the shell's variables).
  mkdir -p $TMPDIR/home
  (cd $TMPDIR && env -u NIX_ATTRS_JSON_FILE -u NIX_ATTRS_SH_FILE \
      HOME=$TMPDIR/home DEVX_TEST_SRC=${./test/hello} ${lib.optionalString iog "DEVX_IOG=1"} \
      ${env} ${./test/run.sh})
  python3 ${./compute-layers.py}
''

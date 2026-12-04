# The size tables in README.md, built from the `*-sizes` jobs (see
# `sizeReport` in default.nix) of every compiler and target that ci.nix
# builds this test for.  update-sizes.sh splices the result into the README;
# run it where nix can build for both systems (x86_64-linux-0, whose builders
# include the Macs).
{ ifdLevel ? 3
, evalSystem ? builtins.currentSystem
, systems ? [ "x86_64-linux" "aarch64-darwin" ]
, nixpkgsVersion ? "unstable"
}:
let
  haskellNix = import ../../default.nix {};
  pkgs = import haskellNix.inputs.nixpkgs-unstable { system = builtins.currentSystem; };
  inherit (pkgs) lib;

  ci = system: import ../../ci.nix { inherit ifdLevel system evalSystem; };

  # ci.nix: <nixpkgs version>.<compiler>.<target>.tests.confluence.<job>
  sizeJobs = tests: lib.attrValues
    (lib.filterAttrs (n: _: lib.hasSuffix "-sizes" n) (tests.confluence or {}));
  attrSets = lib.filterAttrs (_: builtins.isAttrs);
  # One build per row: `static` (pkgsStatic) is musl64 again, and macOS
  # builds the Linux targets only as darwin -> linux crosses of them.
  wanted = system: target:
    if system == "aarch64-darwin" then target == "native" else target != "static";
  reports = lib.concatMap (system:
    lib.concatMap (byTarget:
      lib.concatMap (target: sizeJobs (byTarget.${target}.tests or {}))
        (lib.filter (wanted system) (lib.attrNames (attrSets byTarget))))
      (lib.attrValues (attrSets ((ci system).${nixpkgsVersion} or {}))))
    systems;
in pkgs.runCommand "confluence-sizes-table" {} ''
  cat ${lib.concatMapStringsSep " " (r: "${r}/sizes.tsv") reports} > sizes.tsv
  mkdir $out
  cp sizes.tsv $out/
  # Columns: compiler, order, platform, artifact, bytes, gzip -6 bytes.
  # Compilers in version order, rows in `order`.  The names drop the dots
  # (ghc967, ghc9124, ghc9142llvm, ghc914-sh), so sort on 9.6.7, 9.12.4,
  # 9.14.2llvm and 9.14.99-sh (after the 9.14 releases).
  cut -f1 sizes.tsv | sort -u \
    | sed -E 's/^ghc([0-9])([0-9])([0-9])$/\1.\2.\3\t&/;
              t;
              s/^ghc([0-9])([0-9][0-9])([0-9])([a-z]*)$/\1.\2.\3\4\t&/;
              t;
              s/^ghc([0-9])([0-9][0-9])-(.*)$/\1.\2.99-\3\t&/;
              t;
              s/^.*$/0\t&/' \
    | sort -V -k1,1 | cut -f2 > compilers
  for column in 6 5; do
    awk -F'\t' -v col=$column '
      function size(b) {
        if (b == "") return "–"
        if (b < 1000000) return sprintf("%d KB", (b + 500) / 1000)
        return sprintf("%.2f MB", b / 1000000)
      }
      FNR == NR { cs[++nc] = $1; next }
      {
        key = sprintf("%04d\t%s\t%s", $2, $3, $4)
        if (!(key in seen)) { seen[key] = 1; keys[++nk] = key }
        # Two builds for one cell would silently overwrite each other.
        if ((key, $1) in v) {
          print "two size rows for " $1 ": " key > "/dev/stderr"
          dup = 1; exit 1
        }
        v[key, $1] = $col
      }
      END {
        if (dup) exit 1
        n = asort(keys)
        line = "| Platform | Artifact |"; rule = "|---|---|"
        for (i = 1; i <= nc; i++) { line = line " " cs[i] " |"; rule = rule "---:|" }
        print line; print rule
        for (k = 1; k <= n; k++) {
          split(keys[k], f, "\t")
          line = "| " f[2] " | " f[3] " |"
          for (i = 1; i <= nc; i++) line = line " " size(v[keys[k], cs[i]]) " |"
          print line
        }
      }' compilers sizes.tsv > table-$column.md
  done
  {
    echo "Compressed with gzip -6 (what a web server typically sends, and"
    echo "close to the zips Hydra offers):"
    echo
    cat table-6.md
    echo
    echo "Uncompressed:"
    echo
    cat table-5.md
  } > $out/sizes.md
  cat $out/sizes.md
''

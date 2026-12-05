#!/usr/bin/env bash
# Regenerate the size tables in README.md (between the `sizes:begin` and
# `sizes:end` markers) from the `*-sizes` jobs of every compiler and target
# (sizes.nix).  Extra arguments go to nix-build, for example
#
#   test/confluence/update-sizes.sh --argstr evalSystem x86_64-linux
#
# The README, sizes.nix and this script are not part of the test's source,
# so updating the tables rebuilds nothing.
set -euo pipefail
cd "$(dirname "$0")"
out=$(nix-build --no-out-link sizes.nix "$@")
awk -v table="$out/sizes.md" '
  /<!-- sizes:begin -->/ {
    print
    while ((getline line < table) > 0) print line
    skip = 1
    next
  }
  /<!-- sizes:end -->/ { skip = 0 }
  !skip
' README.md > README.md.new
grep -q '<!-- sizes:end -->' README.md.new
mv README.md.new README.md
echo "README.md updated from $out/sizes.md"

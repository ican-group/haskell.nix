# shellcheck shell=bash
# Run inside a devx shell (`devx run.sh`): checks that its compiler and cabal
# work.  Offline, so the same script runs in the Hydra sandbox and on a
# GitHub runner.  Expects $DEVX_TEST_SRC to point at test/hello; the shell
# itself says what it is ($DEVX_GHC, $DEVX_TARGET, $DEVX_IOG, $DEVX_TOOLS).
set -euo pipefail

ghc=${DEVX_GHC:-ghc}
target=${DEVX_TARGET:-native}
echo "ghc: $($ghc --numeric-version) ($ghc, $target)"
echo "cabal: $(cabal --numeric-version)"
# Cross shells have the target's (prefixed) pkg-config.
pkg_config=${PKG_CONFIG:-pkg-config}
[ "$target" = js ] || echo "pkg-config: $($pkg_config --list-all | wc -l) packages"

# JavaScript programs run with node: their `#!/usr/bin/env node` line does
# not work in the Nix sandbox.
run() { if [ "$target" = js ]; then node "$1"; else "$1"; fi; }

work=$(mktemp -d)
cp -r "$DEVX_TEST_SRC"/. "$work"
chmod -R u+w "$work"
cd "$work"

# Plain GHC (with Template Haskell, where the target supports it).
$ghc -v0 -outputdir ghc-out app/Main.hs -o hello-ghc
[ "$(run ./hello-ghc)" = "Hello from devx" ]

# cabal, with no package repository at all (hello needs only boot
# packages): an empty config file has none, while a missing one gets
# hackage.haskell.org.
export CABAL_DIR="$work/cabal-dir"
: > "$work/cabal.config"
devx_cabal() { cabal --config-file="$work/cabal.config" --offline "$@"; }
devx_cabal build -v0 exe:hello
exe=$(devx_cabal -v0 list-bin exe:hello)
[ "$(run "$exe")" = "Hello from devx" ]
# `cabal run ... -- args` (in a cross shell the wrapper must still give cabal
# the target's compiler).  Not for js: `cabal run` would rely on the
# executable's `#!/usr/bin/env node` line.
if [ "$target" != js ]; then
  [ "$(devx_cabal -v0 run exe:hello -- --ignored-argument)" = "Hello from devx" ]
fi

# A static shell's executables have no dynamic section (no interpreter, no
# shared libraries).
if [ "$target" = static ]; then
  if "${READELF:-readelf}" -d "$exe" | grep -q NEEDED; then
    echo "$exe is not statically linked:" >&2
    "${READELF:-readelf}" -d "$exe" >&2
    exit 1
  fi
  echo "static: OK"
fi

# The IOG libraries, when the shell has them.
if [ -n "${DEVX_IOG:-}" ]; then
  for lib in libsodium libsecp256k1 libblst liblmdb; do
    $pkg_config --exists "$lib" || { echo "$pkg_config cannot find $lib" >&2; exit 1; }
  done
  echo "iog libraries: OK"
fi

# The tools, when the shell has them.
for tool in ${DEVX_TOOLS:-}; do
  echo "$tool: $("$tool" --version 2>&1 | head -1)"
done
echo "devx test: OK"

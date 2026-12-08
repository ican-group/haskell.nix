# Run inside a devx shell (`devx run.sh`): checks that its compiler and cabal
# work.  Offline, so the same script runs in the Hydra sandbox and on a
# GitHub runner.  Expects $DEVX_TEST_SRC to point at test/hello.
set -euo pipefail

echo "ghc: $(ghc --numeric-version)"
echo "cabal: $(cabal --numeric-version)"
echo "pkg-config: $(pkg-config --list-all | wc -l) packages"

work=$(mktemp -d)
cp -r "$DEVX_TEST_SRC"/. "$work"
chmod -R u+w "$work"
cd "$work"

# Plain GHC, with Template Haskell.
ghc -v0 -outputdir ghc-out app/Main.hs -o hello-ghc
[ "$(./hello-ghc)" = "Hello from devx" ]

# cabal, with no package repository at all (hello needs only boot
# packages): an empty config file has none, while a missing one gets
# hackage.haskell.org.
export CABAL_DIR="$work/cabal-dir"
: > "$work/cabal.config"
devx_cabal() { cabal --config-file="$work/cabal.config" --offline "$@"; }
devx_cabal build -v0 exe:hello
[ "$("$(devx_cabal -v0 list-bin exe:hello)")" = "Hello from devx" ]

# The IOG libraries, when the shell has them.
if [ -n "${DEVX_IOG:-}" ]; then
  for lib in libsodium libsecp256k1 libblst liblmdb; do
    pkg-config --exists "$lib" || { echo "pkg-config cannot find $lib" >&2; exit 1; }
  done
fi
echo "devx test: OK"

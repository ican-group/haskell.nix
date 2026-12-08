#!/usr/bin/env bash
# Install a devx shell from an OCI registry into the local Nix store and
# link its `devx` script into /usr/local/bin (or $DEVX_BIN).
#
#   fetch.sh REGISTRY REPOSITORY TAG
#
# e.g. fetch.sh ghcr.io ican-group/devx x86_64-linux.ghc912-iog.  Uses an
# anonymous pull token (public packages), one obtained with $DEVX_TOKEN
# (e.g. a workflow's GITHUB_TOKEN with `packages: read`, for a private
# package), or none if $DEVX_NO_TOKEN is set
# (a local test registry).  Layers are imported in manifest order, skipping
# any whose marker path is already in the store.
#
# Needs: curl, jq, zstd, nix-store (as a trusted user).
set -euo pipefail

registry=$1 repository=$2 tag=$3
bin=${DEVX_BIN:-/usr/local/bin}
scheme=${DEVX_SCHEME:-https}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

auth=()
if [ -z "${DEVX_NO_TOKEN:-}" ]; then
  credentials=()
  [ -n "${DEVX_TOKEN:-}" ] && credentials=(-u "token:$DEVX_TOKEN")
  token=$(curl -fsSL "${credentials[@]}" "$scheme://$registry/token?scope=repository:$repository:pull" | jq -r .token)
  auth=(-H "Authorization: Bearer $token")
fi

curl -fsSL "${auth[@]}" -H "Accept: application/vnd.oci.image.manifest.v1+json" \
  "$scheme://$registry/v2/$repository/manifests/$tag" > "$work/manifest.json"
[ "$(jq -r .artifactType "$work/manifest.json")" = application/vnd.haskell-nix.devx.v1 ] \
  || { echo "$tag is not a devx shell" >&2; exit 1; }
env=$(jq -r '.annotations["org.haskell-nix.devx.env"]' "$work/manifest.json")

n=$(jq '.layers | length' "$work/manifest.json")
for i in $(seq 0 $((n - 1))); do
  name=$(jq -r ".layers[$i].annotations[\"org.haskell-nix.devx.layer\"]" "$work/manifest.json")
  marker=$(jq -r ".layers[$i].annotations[\"org.haskell-nix.devx.marker\"]" "$work/manifest.json")
  digest=$(jq -r ".layers[$i].digest" "$work/manifest.json")
  if nix-store --check-validity "$marker" 2> /dev/null; then
    echo "devx: $name already installed"
    continue
  fi
  echo "devx: fetching $name ($(( $(jq -r ".layers[$i].size" "$work/manifest.json") / 1048576 )) MiB)"
  curl -fsSL "${auth[@]}" "$scheme://$registry/v2/$repository/blobs/$digest" -o "$work/layer"
  [ "sha256:$(sha256sum "$work/layer" | cut -d' ' -f1)" = "$digest" ] \
    || { echo "devx: $name: digest mismatch" >&2; exit 1; }
  zstd -dc "$work/layer" | nix-store --import > /dev/null
  rm "$work/layer"
done

nix-store --check-validity "$env"
mkdir -p "$bin"
ln -sf "$env" "$bin/devx"
echo "devx: $tag installed as $bin/devx"

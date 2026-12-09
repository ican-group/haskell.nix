#!/usr/bin/env bash
# Publish devx shells to an OCI registry.
#
#   publish.sh REPOSITORY SUFFIX INDEX.JSON...
#
# REPOSITORY is e.g. ghcr.io/ican-group/devx (log in with `oras login`
# first), SUFFIX goes on every shell tag (the commit, e.g. `-1a2b3c4d5e6f`),
# and each INDEX.JSON is a devx bundle's index.json (devx/bundle.nix).  Every
# path the indexes list must be in the local Nix store.
#
# Each layer is pushed once, as its own artifact tagged
# `layer.<system>.<name>.<key>`: a layer whose tag already exists (the same
# paths, by its key) is not exported again.  Each shell is then pushed as a
# manifest that lists its layers' blobs, in import order, tagged
# `<system>.<shell><SUFFIX>`.  The registry stores a blob once however many
# manifests list it.
#
# $DEVX_COMMIT, if set, is recorded in each shell's manifest (the workflow's
# promote job reads it).  Needs: nix-store, zstd, oras, jq.  $DEVX_ORAS_FLAGS goes on every oras
# command (e.g. --plain-http for a local test registry).
set -euo pipefail

# DEVX_ORAS_FLAGS is split into words on purpose.
# shellcheck disable=SC2086
oras() {
  case $1 in
    blob|manifest) command oras "$1" "$2" ${DEVX_ORAS_FLAGS:-} "${@:3}" ;;
    *) command oras "$1" ${DEVX_ORAS_FLAGS:-} "${@:2}" ;;
  esac
}

repo=$1 suffix=$2
shift 2

layerType=application/vnd.haskell-nix.devx.layer.v1.nix-export+zstd
shellType=application/vnd.haskell-nix.devx.v1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# OCI 1.1's empty config, which every manifest here uses.
printf '{}' > "$work/empty.json"
emptyDigest=sha256:$(sha256sum "$work/empty.json" | cut -d' ' -f1)
oras blob push "$repo@$emptyDigest" "$work/empty.json" > /dev/null

for index in "$@"; do
  system=$(jq -r .system "$index")
  shell=$(jq -r .shell "$index")
  descriptors=()
  for i in $(seq 0 $(( $(jq '.layers | length' "$index") - 1 ))); do
    name=$(jq -r ".layers[$i].name" "$index")
    key=$(jq -r ".layers[$i].key" "$index")
    marker=$(jq -r ".layers[$i].marker" "$index")
    tag="layer.$system.$name.${key:0:16}"
    if ! oras manifest fetch "$repo:$tag" > "$work/layer.json" 2> /dev/null; then
      echo "exporting $tag ($(jq ".layers[$i].paths | length" "$index") paths)"
      # One `--export` (xargs could split the list over several, whose
      # concatenated streams `--import` would stop reading after the first).
      # It writes the paths in the order given: dependencies first.
      mapfile -t paths < <(jq -r ".layers[$i].paths[]" "$index")
      nix-store --export "${paths[@]}" | zstd -q -12 -T0 > "$work/layer.zst"
      (cd "$work" && oras push --artifact-type "$layerType" \
        --annotation "org.haskell-nix.devx.layer=$name" \
        --annotation "org.haskell-nix.devx.key=$key" \
        --annotation "org.haskell-nix.devx.marker=$marker" \
        "$repo:$tag" "layer.zst:$layerType" > /dev/null)
      oras manifest fetch "$repo:$tag" > "$work/layer.json"
    else
      echo "reusing $tag"
    fi
    # The layer's blob, annotated so a client can skip a layer it has.
    descriptors+=("$(jq -c --arg name "$name" --arg marker "$marker" \
      '.layers[0] | .annotations = {"org.haskell-nix.devx.layer": $name, "org.haskell-nix.devx.marker": $marker}' \
      "$work/layer.json")")
  done
  printf '%s\n' "${descriptors[@]}" | jq -s \
    --arg type "$shellType" --arg emptyDigest "$emptyDigest" \
    --arg env "$(jq -r .env "$index")" --arg compiler "$(jq -r .compiler "$index")" \
    --arg commit "${DEVX_COMMIT:-}" '{
      schemaVersion: 2,
      mediaType: "application/vnd.oci.image.manifest.v1+json",
      artifactType: $type,
      config: { mediaType: "application/vnd.oci.empty.v1+json", digest: $emptyDigest, size: 2 },
      layers: .,
      annotations: ({ "org.haskell-nix.devx.env": $env, "org.haskell-nix.devx.compiler": $compiler }
        + if $commit == "" then {} else { "org.haskell-nix.devx.commit": $commit } end)
    }' > "$work/manifest.json"
  oras manifest push "$repo:$system.$shell$suffix" "$work/manifest.json" > /dev/null
  echo "pushed $system.$shell$suffix"
done

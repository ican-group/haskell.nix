#!/usr/bin/env bash
# Delete old devx shells and the layers only they used from a GHCR package.
#
#   cleanup.sh ORG PACKAGE KEEP [--dry-run]
#
# e.g. cleanup.sh ican-group devx 10.  Keeps
#   * every version a mutable `<system>.<shell>` tag points at;
#   * the shells of the KEEP most recently published commits
#     (`<system>.<shell>-<commit12>` tags);
#   * every layer (`layer.*` tag) whose blob a kept shell lists;
#   * untagged and layer versions less than a day old (a publish in
#     progress pushes, or reuses, layers before the shells that list them);
# and deletes every other version.  Needs gh (with a token that can delete
# the package's versions), oras (logged in to ghcr.io) and jq.
set -euo pipefail

org=$1 package=$2 keep=$3 dry=${4:-}
repo=ghcr.io/$org/$package
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

gh api --paginate "/orgs/$org/packages/container/$package/versions?per_page=100" \
  --jq '.[] | {id, digest: .name, created: .created_at, tags: .metadata.container.tags}' \
  | jq -s . > "$work/versions.json"
echo "$(jq length "$work/versions.json") versions"

# The commits, newest first, by when their shells were pushed.
jq -r '[.[] | .created as $c | .tags[] | select(test("^[^.]+\\.[^.]+-[0-9a-f]{12}$"))
          | {commit: .[-12:], created: $c}]
       | group_by(.commit) | map(max_by(.created)) | sort_by(.created) | reverse
       | .[].commit' "$work/versions.json" > "$work/commits"
head -n "$keep" "$work/commits" > "$work/keep-commits"
echo "keeping the shells of: $(xargs < "$work/keep-commits")"

# Shell versions to keep: a mutable tag, or a kept commit's tag.
jq -r --rawfile keep "$work/keep-commits" '
  ($keep | split("\n") | map(select(length > 0))) as $k
  | .[] | select(.tags | any(test("^layer\\.") | not))
  | select(.tags | any(
      (test("^[^.]+\\.[^.]+-[0-9a-f]{12}$") | not)
      or (.[-12:] as $c | $k | index($c) != null)))
  | .digest' "$work/versions.json" > "$work/keep-shells"

# The blobs the kept shells list.
: > "$work/keep-blobs"
while read -r digest; do
  oras manifest fetch "$repo@$digest" | jq -r '.layers[].digest' >> "$work/keep-blobs"
done < "$work/keep-shells"
sort -u -o "$work/keep-blobs" "$work/keep-blobs"

now=$(date -u +%s)
deleted=0
while read -r v; do
  id=$(jq -r .id <<<"$v") digest=$(jq -r .digest <<<"$v")
  tags=$(jq -r '.tags | join(",")' <<<"$v")
  created=$(date -u -d "$(jq -r .created <<<"$v")" +%s)
  if [ -z "$tags" ] || [[ $tags == layer.* ]]; then
    [ $((now - created)) -lt 86400 ] && continue
  fi
  if [ -z "$tags" ]; then
    why="untagged"
  elif [[ $tags == layer.* ]]; then
    blob=$(oras manifest fetch "$repo@$digest" | jq -r '.layers[0].digest')
    grep -qxF "$blob" "$work/keep-blobs" && continue
    why="layer no kept shell uses"
  else
    grep -qxF "$digest" "$work/keep-shells" && continue
    why="shell of an old commit"
  fi
  echo "delete $id ($tags): $why"
  if [ -z "$dry" ]; then
    gh api -X DELETE "/orgs/$org/packages/container/$package/versions/$id" > /dev/null
  fi
  deleted=$((deleted + 1))
done < <(jq -c '.[]' "$work/versions.json")
echo "${dry:+would have }deleted $deleted versions"

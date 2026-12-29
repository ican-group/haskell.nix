# `nix run .#update-internal-plans [CHECKOUT]`: regenerates the plans
# haskell.nix ships (plans/hackage for hackage tools and packages,
# plans/hadrian for hadrian, plans/tools for other tools), for the compilers CI uses, natively on each of
# SYSTEMS (default x86_64-linux and aarch64-darwin).  Every plan is solved on
# the machine running it (its `evalSystem`), so darwin plans need no darwin
# evaluator, but evaluating them builds a few small darwin derivations (the
# compilers' patched sources, the dummy `ghc-pkg dump`), so it needs a
# darwin builder.  Run it in a haskell.nix checkout and commit the result.
{ writeShellApplication, nix-eval-jobs, coreutils, gnugrep, gawk, findutils, gnused }:
writeShellApplication {
  name = "update-internal-plans";
  runtimeInputs = [ nix-eval-jobs coreutils gnugrep gawk findutils gnused ];
  text = ''
    root=$(realpath "''${1:-$PWD}")
    if [ ! -f "$root/ci.nix" ] || [ ! -d "$root/overlays" ]; then
      echo "update-internal-plans: run it in a haskell.nix checkout (or pass the checkout's path)" >&2
      exit 1
    fi
    tmp=$(mktemp -d)
    failed=0
    : > "$tmp/plans"
    for system in ''${SYSTEMS:-x86_64-linux aarch64-darwin}; do
      echo "update-internal-plans: collecting plans for $system ..." >&2
      status=0
      HASKELL_NIX_COLLECT_PLANS=1 nix-eval-jobs --workers "''${WORKERS:-4}" --max-memory-size 6144 \
        --arg haskellNix "$root" --argstr system "$system" --argstr evalSystem "''${EVAL_SYSTEM:-x86_64-linux}" \
        "$root/scripts/internal-plans-jobs.nix" \
        > "$tmp/$system.jobs" 2> "$tmp/$system.log" || status=$?
      grep -o 'HASKELL_NIX_PLAN [^ ]* [^ ]*' "$tmp/$system.log" >> "$tmp/plans" || true
      # A run that was killed or crashed did not reach every job: keep the
      # old plans, as for failed jobs.
      if [ "$status" != 0 ]; then
        echo "update-internal-plans: nix-eval-jobs exited with status $status for $system (old plans are kept; see $tmp/$system.log)" >&2
        failed=1
      fi
      errors=$(grep -c '"error"' "$tmp/$system.jobs" || true)
      if [ "$errors" != 0 ]; then
        echo "update-internal-plans: $errors jobs failed to evaluate for $system (their plans are not updated; see $tmp/$system.jobs)" >&2
        failed=1
      fi
    done
    sort -u -o "$tmp/plans" "$tmp/plans"
    # shellcheck disable=SC2046
    nix-store -r --quiet $(awk '{print $2}' "$tmp/plans") > /dev/null
    # The same plan can come from several jobs (e.g. each nixpkgs version's
    # hello), as different derivations: their store paths (haskell.nix's
    # own repositories) differ, which the loader allows for.  Anything
    # else differing is an error.
    conflicts=0
    for target in $(awk '{print $3}' "$tmp/plans" | sort | uniq -d); do
      n=$(grep " $target\$" "$tmp/plans" | while read -r _ drv _; do
          sed -E 's|/nix/store/[a-z0-9]{32}-|/nix/store/HASH-|g' "$(nix-store -q --outputs "$drv")" | sha256sum
        done | sort -u | wc -l)
      if [ "$n" != 1 ]; then
        echo "update-internal-plans: different plans for $target" >&2
        conflicts=1
      fi
    done
    if [ "$conflicts" = 1 ]; then exit 1; fi
    # Old plans go only when every job evaluated (a failed job's plans
    # stay), and only those for the platforms just collected: a run for
    # fewer SYSTEMS keeps the other platforms' plans.  A plan file is
    # `plan-<compiler>-v<builder>-<platform>.json`.
    if [ "$failed" = 0 ]; then
      platformOf() { sed -E 's|^(.*/)?plan-.*-v[0-9]+-(.*)\.json$|\2|'; }
      awk '{print $3}' "$tmp/plans" | platformOf | sort -u > "$tmp/platforms"
      for dir in "$root/plans/hackage" "$root/plans/hadrian" "$root/plans/tools"; do
        [ -d "$dir" ] || continue
        find "$dir" -name 'plan-*.json' | while IFS= read -r file; do
          if grep -qxF "$(echo "$file" | platformOf)" "$tmp/platforms"; then rm "$file"; fi
        done
        find "$dir" -mindepth 1 -type d -empty -delete
      done
    fi
    sort -u -k3,3 "$tmp/plans" | while read -r _ drv target; do
      mkdir -p "$root/$(dirname "$target")"
      cat "$(nix-store -q --outputs "$drv")" > "$root/$target"
    done
    count=$(awk '{print $3}' "$tmp/plans" | sort -u | wc -l)
    echo "update-internal-plans: wrote $count plans, $(du -sh --apparent-size "$root/plans" | cut -f1)" >&2
    if [ "$failed" = 0 ]; then rm -rf "$tmp"; fi
  '';
}

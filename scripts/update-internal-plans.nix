# `nix run .#update-internal-plans [CHECKOUT]`: regenerates the plans
# haskell.nix ships (plans/hackage for hackage tools and packages,
# plans/hadrian for hadrian), for the compilers CI uses, natively on each of
# SYSTEMS (default x86_64-linux and aarch64-darwin).  Every plan is solved on
# the machine running it (its `evalSystem`), so darwin plans need no darwin
# evaluator.  Run it in a haskell.nix checkout and commit the result.
{ writeShellApplication, nix-eval-jobs, coreutils, gnugrep, gawk, findutils }:
writeShellApplication {
  name = "update-internal-plans";
  runtimeInputs = [ nix-eval-jobs coreutils gnugrep gawk findutils ];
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
      HASKELL_NIX_COLLECT_PLANS=1 nix-eval-jobs --workers "''${WORKERS:-4}" --max-memory-size 6144 \
        --arg haskellNix "$root" --argstr system "$system" --argstr evalSystem "''${EVAL_SYSTEM:-x86_64-linux}" \
        "$root/scripts/internal-plans-jobs.nix" \
        > "$tmp/$system.jobs" 2> "$tmp/$system.log" || true
      grep -o 'HASKELL_NIX_PLAN [^ ]* [^ ]*' "$tmp/$system.log" >> "$tmp/plans" || true
      errors=$(grep -c '"error"' "$tmp/$system.jobs" || true)
      if [ "$errors" != 0 ]; then
        echo "update-internal-plans: $errors jobs failed to evaluate for $system (their plans are not updated; see $tmp/$system.jobs)" >&2
        failed=1
      fi
    done
    sort -u -o "$tmp/plans" "$tmp/plans"
    dups=$(awk '{print $3}' "$tmp/plans" | sort | uniq -d)
    if [ -n "$dups" ]; then
      echo "update-internal-plans: different plans for the same file:" >&2
      echo "$dups" >&2
      exit 1
    fi
    # shellcheck disable=SC2046
    nix-store -r $(awk '{print $2}' "$tmp/plans") > /dev/null
    # Old plans go only when every job evaluated (a failed job's plans stay).
    if [ "$failed" = 0 ]; then rm -rf "$root/plans/hackage" "$root/plans/hadrian"; fi
    while read -r _ drv target; do
      mkdir -p "$root/$(dirname "$target")"
      cat "$(nix-store -q --outputs "$drv")" > "$root/$target"
    done < "$tmp/plans"
    echo "update-internal-plans: wrote $(wc -l < "$tmp/plans") plans, $(du -sh --apparent-size "$root/plans" | cut -f1)" >&2
    if [ "$failed" = 0 ]; then rm -rf "$tmp"; fi
  '';
}

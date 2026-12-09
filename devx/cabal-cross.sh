# shellcheck shell=bash
# `cabal` in a cross (static or js) devx shell: the build machine's cabal,
# told to build with the target's tools.  devx/shell.nix fills in @cabal@
# and @flags@.
#
# The flags go straight after the subcommand, so they reach cabal even when
# the command line has `--` (`cabal run exe -- args`).  Global options before
# the subcommand are skipped, with the value of those that take one as a
# separate argument (`cabal --config-file FILE build`).  Commands that build
# nothing get no extra flags.
args=("$@")
i=0
while [ "$i" -lt "${#args[@]}" ]; do
  case "${args[$i]}" in
    --config-file|--http-transport|--store-dir|--logs-dir|--project-dir|--project-file|--remote-repo-cache|--world-file|--active-repositories)
      i=$((i + 2)) ;;
    -*) i=$((i + 1)) ;;
    *) break ;;
  esac
done
case "${args[$i]:-}" in
  build|run|test|bench|install|repl|exec|list-bin|haddock|configure|freeze|target|v2-*|new-*)
    # shellcheck disable=SC2054,SC2206 # @flags@ is a list of words
    flags=(@flags@)
    exec @cabal@ "${args[@]:0:$((i + 1))}" "${flags[@]}" "${args[@]:$((i + 1))}" ;;
  *)
    exec @cabal@ "$@" ;;
esac

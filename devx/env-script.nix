# The `devx` script of a shell: it sets up the shell's environment (as
# `nix develop` does, by sourcing stdenv's setup.sh) and then sources the
# script given as its argument, so a GitHub workflow can use
# `shell: devx {0}`.  Built at evaluation time from the shell's attributes,
# with no import-from-derivation.  Ported from ican-group/devx's mkEnvScript.
{ pkgs, shell }:
let
  inherit (pkgs) lib;

  drvEnv = pkgs.devShellTools.unstructuredDerivationInputEnv {
    inherit (shell) drvAttrs;
  } // pkgs.devShellTools.derivationOutputEnv {
    outputList = shell.outputs;
    outputMap = shell;
  };

  # Everything setup.sh needs (stdenv, the build inputs, the shell's own
  # variables), but none of the builder's internals.
  exportable = lib.filterAttrs (varName: value:
    ! lib.elem varName [
      "out" "outputs" "args" "builder"
      "__structuredAttrs" "__ignoreNulls"
      "preferLocalBuild" "allowSubstitutes"
      "allowedReferences" "allowedRequisites"
      "disallowedReferences" "disallowedRequisites"
      "shellHook"
      "__darwinAllowLocalNetworking" "__sandboxProfile"
      "__propagatedSandboxProfile" "__impureHostDeps"
      "__propagatedImpureHostDeps"
    ]
    && value != "" && value != null
    && ! lib.isList value && ! lib.isAttrs value && ! lib.isFunction value
  ) drvEnv;
in pkgs.writeTextFile {
  name = "devx";
  executable = true;
  text = ''
    #!${pkgs.bash}/bin/bash
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList (varName: value:
      "declare -x ${varName}=${lib.escapeShellArg (toString value)}") exportable)}

    # Outside a Nix build setup.sh still expects the builder's variables.
    if [ -z "''${NIX_BUILD_TOP:-}" ]; then
      export NIX_BUILD_TOP="$(mktemp -d)"
      export TMPDIR="$NIX_BUILD_TOP" TMP="$NIX_BUILD_TOP" TEMP="$NIX_BUILD_TOP" TEMPDIR="$NIX_BUILD_TOP"
      export NIX_STORE=/nix/store
      export out="$NIX_BUILD_TOP/out"
      mkdir -p "$out"
    fi

    # Let the cc-wrapper accept -I/-L outside the store (cabal's store).
    export NIX_ENFORCE_PURITY=
    # GHC passes --target=aarch64-apple-darwin; the wrapper's arm64 spelling
    # makes it warn on every call.
    export NIX_CC_WRAPPER_SUPPRESS_TARGET_WARNING=1

    _DEVX_HOME="''${HOME:-}"
    source "$stdenv/setup"
    # setup.sh turns on strict mode and may reset HOME.
    set +eu +o pipefail
    [ -n "$_DEVX_HOME" ] && export HOME="$_DEVX_HOME"
    unset _DEVX_HOME
    export TERM="''${TERM:-dumb}"

    ${shell.shellHook or ""}

    # The script given (a GitHub step's, with `shell: devx {0}`) stops at the
    # first failing command, as with GitHub's own `bash` shell.
    if [ -n "''${1:-}" ]; then
      set -eo pipefail
      source "$1"
    fi
  '';
}

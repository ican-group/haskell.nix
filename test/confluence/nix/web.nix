# Jobs for the web targets: a static page around the `confluence` exe, zipped
# for Hydra, and a headless node run of that page (`web/harness.mjs`) that
# replays the self-test's taps as pointer events and checks every frame.
#
#   ghcjs:  index.html + all.js (the exe without its `#!` line).  Needs the
#           GHC.JS.Foreign.Callback API (GHC >= 9.8); older compilers only get
#           the self-test.
#   wasi32: index.html + the stripped reactor (confluence.wasm, which
#           boot-wasm.js fetches, so the page has to be served over http) +
#           the JSFFI glue from the compiler's post-link.mjs + a small WASI
#           shim.
{ stdenv, lib, haskellLib, pkgsBuildBuild, project, expected, llvmStrip, sizeReport, ... }:

let
  inherit (stdenv.hostPlatform) isGhcjs isWasm;
  ghc = project.pkg-set.config.ghc.package;
  exe = project.hsPkgs.confluence.components.exes.confluence;
  web = builtins.path { path = ../web; name = "confluence-web-src"; };
  nodejs = pkgsBuildBuild.nodejs;

  enabled = (isGhcjs && builtins.compareVersions ghc.version "9.8" >= 0) || isWasm;

  # The page, as a directory a static file server (or file://) can serve.
  # ghcjs: all.js is shrunk with Closure Compiler ADVANCED_OPTIMIZATIONS
  # (dead-code removal and renaming).  ADVANCED renames every global and
  # property it has no externs for, so it gets GHC's RTS externs: what GHC's
  # JS linker writes as all.externs.js (rtsExterns in
  # GHC.StgToJS.Linker.Linker), which the exe's install does not keep.  The
  # FFI code in frontend/js and platform/js uses only browser APIs (covered
  # by `--env BROWSER`) and RTS properties renamed along with the RTS.
  rtsExterns = pkgsBuildBuild.runCommand "ghc-js-rts-externs.js" {} ''
    {
      printf '/** @externs @suppress {duplicate} */\n'
      for i in $(seq 1 16384); do printf '/** @type {*} */\nObject.d%d;\n' "$i"; done
      for f in m f cc t size i n a r s mv; do printf '/** @type {*} */\nObject.%s;\n' "$f"; done
      cat <<'JS'
    /** @type {string} */ var __dirname;
    /** @const */ var NodeJS = {};
    /** @interface */ NodeJS.Stream = function () {};
    /** @template THIS @this {THIS} @return {THIS} */ NodeJS.Stream.prototype.on = function() {};
    /** @return {boolean} */ NodeJS.Stream.prototype.write = function() {};
    /** @interface */ NodeJS.ProcessVersions = function() {};
    /** @type {string} */ NodeJS.ProcessVersions.prototype.node;
    /** @interface */ NodeJS.Process = function() {};
    /** @type {!NodeJS.Stream} */ NodeJS.Process.prototype.stderr;
    /** @type {!NodeJS.Stream} */ NodeJS.Process.prototype.stdin;
    /** @type {!NodeJS.Stream} */ NodeJS.Process.prototype.stdout;
    /** @type {!NodeJS.ProcessVersions} */ NodeJS.Process.prototype.versions;
    /** @type {string} */ NodeJS.Process.prototype.version;
    /** @return {?} */ NodeJS.Process.prototype.exit = function() {};
    /** @type {!Array<string>} */ NodeJS.Process.prototype.argv;
    /** @type {!NodeJS.Process} */ var process;
    /** @extends {Uint8Array} @constructor */ function Buffer(arg1, encoding) {};
    /** @return {!Buffer} */ Buffer.alloc = function() {};
    /** @type {*} */ var Module;
    /** @type {!Int8Array} */ Module.HEAP8;
    /** @type {!Uint8Array} */ Module.HEAPU8;
    /** @return {number} */ Module.getEmptyTableSlot = function() {};
    /** @return {*} */ Module._free = function() {};
    /** @return {*} */ Module._malloc = function() {};
    /** @type {*} */ var putstr;
    /** @type {*} */ var printErr;
    /** @type {*} */ var debug;
    JS
    } > $out
  '';

  site = stdenv.mkDerivation {
    name = "confluence-web-site";
    nativeBuildInputs = [ nodejs pkgsBuildBuild.coreutils ]
      ++ lib.optional isGhcjs pkgsBuildBuild.closurecompiler;
    buildCommand = ''
      mkdir -p $out
      exe=${exe}/bin/${exe.exeName}
    '' + lib.optionalString isGhcjs ''
      cp ${web}/index-js.html $out/index.html
      # The exe is all.js behind a `#!/usr/bin/env node` line, which Closure
      # rejects.
      sed '1{/^#!/d}' "$exe" > all.in.js
      # GHC 9.8's JS linker leaves ~1100 references to names it never
      # defines (dropped `h$$...` closures, unimplemented RTS functions).
      # Unminified they throw only if reached; `undefinedVars` off keeps
      # them that way instead of failing the compile.
      closure-compiler --compilation_level ADVANCED --env BROWSER \
        --language_in ECMASCRIPT_NEXT --language_out ECMASCRIPT_2022 \
        --externs ${rtsExterns} --warning_level QUIET \
        --jscomp_off undefinedVars \
        --js all.in.js --js_output_file $out/all.js
      echo "all.js: $(wc -c < all.in.js) -> $(wc -c < $out/all.js) bytes"
    '' + lib.optionalString isWasm ''
      cp ${web}/index-wasm.html $out/index.html
      cp ${web}/wasi-shim.js ${web}/boot-wasm.js $out/

      # The JSFFI glue.  post-link.mjs reads the reactor's ghc_wasm_jsffi
      # custom section, so this also checks that the section survived the
      # build (stripping).  9.14 checks that it is run by its own path, hence
      # readlink -f.
      libdir=$(${ghc}/bin/${ghc.targetPrefix}ghc --print-libdir)
      node "$(readlink -f "$libdir/post-link.mjs")" -i "$exe" -o glue.mjs
      if ! grep -q confluenceMain "$exe"; then
        echo "confluenceMain is not exported from $exe" >&2
        exit 1
      fi
      # post-link.mjs writes an ES module (with a top-level await) whose only
      # export is `export default (__exports) => {...}`.  Wrap it as a classic
      # script that sets a promise of that function, like the page's other
      # scripts (which harness.mjs can then load the same way).
      if [ "$(grep -c '^export default ' glue.mjs)" != 1 ] \
         || grep -Eq '^\s*(import|export) ' <(grep -v '^export default ' glue.mjs); then
        echo "unexpected post-link.mjs output:" >&2
        grep -En '^\s*(import|export) ' glue.mjs >&2
        exit 1
      fi
      {
        echo '// Generated by post-link.mjs; wrapped as a classic script.'
        echo 'globalThis.ghcWasmJsffi = (async () => {'
        sed 's/^export default /return /' glue.mjs
        echo '})();'
      } > $out/ghc_wasm_jsffi.js
      # The JSFFI section is only read by post-link.mjs (above); the browser
      # needs none of the custom sections.
      ${llvmStrip} --strip-all "$exe" -o $out/confluence.wasm
    '';
    meta.platforms = lib.platforms.all;
  };

  bundle = stdenv.mkDerivation {
    name = "confluence-web-bundle";
    nativeBuildInputs = [ pkgsBuildBuild.zip ];
    buildCommand = ''
      mkdir -p $out/nix-support
      cp -r ${site} confluence
      chmod -R u+w confluence
      cat > confluence/README.txt <<'EOF'
      Confluence: a tap-only puzzle about wave fronts meeting.

      ${if isWasm then ''
      Serve this directory (browsers do not let a page fetch confluence.wasm
      from file://), e.g. with `python3 -m http.server`, and open index.html.
      '' else ''
      Open index.html in a browser (or serve this directory, e.g. with
      `python3 -m http.server`).
      ''}Click or touch the board to place drops;
      tap a drop again to change its delay; tap Release to send out the
      waves.  Bloom every seed to clear the level.  index.html?level=N starts
      at level N.
      EOF
      zip -r $out/confluence-${stdenv.hostPlatform.config}.zip confluence
      echo "file binary-dist $out/confluence-${stdenv.hostPlatform.config}.zip" \
        > $out/nix-support/hydra-build-products
    '';
    meta.platforms = lib.platforms.all;
  };

  # Load the page's scripts into a stub DOM under node and replay the golden
  # taps, checking the canvas checksum after each.
  harness = stdenv.mkDerivation {
    name = "confluence-web-harness";
    nativeBuildInputs = [ nodejs ];
    buildCommand = ''
      node ${web}/harness.mjs ${expected} ${site} | tee $out
    '';
    meta.platforms = lib.platforms.all;
  };
in lib.optionalAttrs enabled ({
  build-web = exe;
  web-site = site;
  web-bundle = bundle;
  web-harness = harness;
  web-sizes = sizeReport "web-sizes" (if isGhcjs then [
    { order = 10; platform = "Web, GHC JavaScript backend";
      artifact = "`all.js` (Closure Compiler ADVANCED)"; files = "${site}/all.js"; }
    { order = 11; platform = "Web, GHC JavaScript backend";
      artifact = "the whole page"; files = "${site}/*"; }
  ] else [
    { order = 20; platform = "Web, wasm";
      artifact = "`confluence.wasm`"; files = "${site}/confluence.wasm"; }
    { order = 21; platform = "Web, wasm";
      artifact = "the whole page"; files = "${site}/*"; }
  ]);
} // lib.optionalAttrs isGhcjs {
  # Under node the page's exe finds no `document`: it prints the platform
  # facts and exits 0.
  run-web-node = haskellLib.check exe;
})

// Start the confluence reactor: fetch the module, instantiate it with the WASI
// shim and the JSFFI glue, run `_initialize` (the RTS start-up) and then the
// Haskell export `confluenceMain`, which takes over the canvas.
globalThis.confluenceReady = (async () => {
  const response = await fetch("confluence.wasm");
  if (!response.ok) throw new Error(`confluence.wasm: HTTP ${response.status}`);
  // Not instantiateStreaming: that needs the server to send
  // application/wasm, which simple static servers may not.
  const bytes = await response.arrayBuffer();

  const mkJsffi = await globalThis.ghcWasmJsffi;
  const wasi = globalThis.makeWasiShim();
  // The glue reads exports (memory, rts_* functions) through this object.
  const __exports = {};
  const { instance } = await WebAssembly.instantiate(bytes, {
    wasi_snapshot_preview1: wasi.imports,
    ghc_wasm_jsffi: mkJsffi(__exports),
  });
  Object.assign(__exports, instance.exports);
  wasi.setMemory(instance.exports.memory);
  instance.exports._initialize();
  await instance.exports.confluenceMain();
})();

globalThis.confluenceReady.catch((e) => {
  console.error(e);
  const facts = document.getElementById("facts");
  if (facts) facts.textContent = "confluence failed to start: " + e;
});

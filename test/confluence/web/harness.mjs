// Headless check of a confluence web bundle (ghcjs or wasm) under node.
//
//   node harness.mjs EXPECTED SITE_DIR
//
// For each level in EXPECTED (expected-selftest.txt) it loads the scripts of
// SITE_DIR/index.html, in order, into a fresh context with a stub DOM (a
// canvas that records putImageData, pointer events, fake timers) and
// `location.search = "?level=N"`.  It then checks the FNV-1a checksum of the
// RGBA frame on the canvas:
//
//   level N start H        after start-up
//   level N tap X Y H      after a pointerdown at (X, Y) and running every
//                          pending timer (the release animation) until idle
//
// `won` lines are not checked here (the frames before them already are).
// Exits non-zero on any mismatch.

import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { webcrypto } from "node:crypto";

const [expectedFile, siteDir] = process.argv.slice(2);
if (!expectedFile || !siteDir) {
  console.error("usage: node harness.mjs EXPECTED SITE_DIR");
  process.exit(2);
}

const W = 360, H = 520;

// FNV-1a over bytes, as Confluence.Raster.checksum.
function fnv1a(data) {
  let h = 2166136261;
  for (let i = 0; i < data.length; i++) {
    h ^= data[i];
    h = Math.imul(h, 16777619) >>> 0;
  }
  return h >>> 0;
}

// Group the golden lines by level.
function parseExpected(text) {
  const levels = new Map();
  for (const line of text.split("\n")) {
    const w = line.trim().split(/\s+/);
    if (w.length < 3 || w[0] !== "level") continue;
    const n = parseInt(w[1], 10);
    if (!levels.has(n)) levels.set(n, { start: null, taps: [] });
    const l = levels.get(n);
    if (w[2] === "start") l.start = w[3];
    else if (w[2] === "tap") l.taps.push({ x: +w[3], y: +w[4], hex: w[5] });
  }
  return levels;
}

// The page's scripts, in document order.
function pageScripts(dir) {
  const html = fs.readFileSync(path.join(dir, "index.html"), "utf8");
  const srcs = [...html.matchAll(/<script\s+src="([^"]+)"\s*>\s*<\/script>/g)].map((m) => m[1]);
  if (srcs.length === 0) throw new Error("no <script src> in index.html");
  return srcs.map((s) => ({ name: s, code: stripShebang(fs.readFileSync(path.join(dir, s), "utf8")) }));
}

function stripShebang(code) {
  return code.startsWith("#!") ? code.slice(code.indexOf("\n") + 1) : code;
}

const macrotask = () => new Promise((r) => setImmediate(r));

// A stub browser for one page load.
function makePage(level) {
  const log = [];
  const frames = [];
  const timers = new Map();
  let nextTimer = 1, now = 0;

  // Timers are run in (fake) time order by settle().  Intervals (the
  // frontend's animation), immediates and animation frames keep the page
  // busy; a plain timeout with a delay does not, because the ghcjs RTS always
  // keeps one pending (its periodic GC wake-up).
  const addTimer = (repeat, busy) => (f, ms = 0, ...args) => {
    const id = nextTimer++;
    const delay = Math.max(0, ms | 0);
    timers.set(id, { id, f, args, delay, due: now + delay, repeat,
                     busy: busy || repeat || delay === 0, seq: id });
    return id;
  };
  const clearTimer = (id) => { timers.delete(id); };

  const elements = new Map();
  const makeElement = (tag) => ({
    tagName: tag.toUpperCase(), id: "", textContent: "", style: {}, children: [],
    appendChild(c) { this.children.push(c); if (c.id) elements.set(c.id, c); return c; },
    addEventListener() {}, setAttribute() {},
  });
  const makeCanvas = () => {
    const canvas = makeElement("canvas");
    canvas.width = 300;
    canvas.height = 150;
    canvas.listeners = {};
    canvas.addEventListener = (t, f) => { (canvas.listeners[t] ||= []).push(f); };
    // As if shown at twice the size, so the frontend must scale.
    canvas.getBoundingClientRect = () => ({ left: 10, top: 20, width: 2 * canvas.width, height: 2 * canvas.height });
    const ctx = {
      createImageData: (w, h) => ({ width: w, height: h, data: new Uint8ClampedArray(w * h * 4) }),
      putImageData(img, x, y) {
        if (img.width !== W || img.height !== H || x !== 0 || y !== 0) {
          throw new Error(`putImageData of ${img.width}x${img.height} at ${x},${y}`);
        }
        frames.push(fnv1a(img.data));
      },
    };
    canvas.getContext = (kind) => (kind === "2d" ? ctx : null);
    return canvas;
  };
  const body = makeElement("body");
  const document = {
    body,
    getElementById: (id) => elements.get(id) || null,
    createElement: (tag) => (tag === "canvas" ? makeCanvas() : makeElement(tag)),
  };

  const out = (...a) => log.push(a.map(String).join(" "));
  const sandbox = {
    document,
    location: { search: `?level=${level}`, href: `http://harness/index.html?level=${level}` },
    navigator: { userAgent: "confluence-harness", hardwareConcurrency: 1 },
    performance, crypto: webcrypto, TextDecoder, TextEncoder, atob, btoa,
    // The wasm page fetches its module: serve the files of SITE_DIR.
    fetch: async (url) => {
      const file = path.join(siteDir, String(url));
      if (!fs.existsSync(file)) return { ok: false, status: 404 };
      const data = fs.readFileSync(file);
      return {
        ok: true, status: 200,
        arrayBuffer: async () => data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength),
      };
    },
    console: { log: out, info: out, warn: out, error: out, debug: out },
    setTimeout: addTimer(false, false), setInterval: addTimer(true, false),
    clearTimeout: clearTimer, clearInterval: clearTimer,
    // Both RTSes run their schedulers from setImmediate when it exists.
    setImmediate: (f, ...args) => addTimer(false, true)(f, 0, ...args),
    clearImmediate: clearTimer,
    requestAnimationFrame: (f) => addTimer(false, true)(() => f(now), 16),
    cancelAnimationFrame: clearTimer,
  };
  sandbox.window = sandbox;
  sandbox.self = sandbox;
  const context = vm.createContext(sandbox);

  // Let promises and (fake) timers run until nothing keeps the page busy.
  async function settle() {
    for (let i = 0; i < 100000; i++) {
      await macrotask();
      if (![...timers.values()].some((t) => t.busy)) return;
      let next = null;
      for (const t of timers.values()) {
        if (!next || t.due < next.due || (t.due === next.due && t.seq < next.seq)) next = t;
      }
      now = next.due;
      if (next.repeat) { next.due = now + Math.max(1, next.delay); next.seq = nextTimer++; }
      else timers.delete(next.id);
      next.f(...next.args);
    }
    throw new Error("timers never went idle");
  }

  return {
    log, frames, context, settle,
    canvas: () => elements.get("confluence"),
    // Each script runs in its own function scope.  In a vm context every
    // write to a global goes through a node interceptor, and the ghcjs RTS
    // keeps its registers and stack pointer in top-level `var`s: run as
    // globals, a frame takes seconds.  The page's scripts only share what
    // they put on globalThis explicitly, so this changes nothing else.
    load(script) {
      vm.runInContext(`(function () {\n${script.code}\n}).call(globalThis);`,
                      context, { filename: script.name, lineOffset: -1 });
    },
  };
}

async function runLevel(scripts, n, exp) {
  const page = makePage(n);
  const errors = [];
  for (const s of scripts) page.load(s);
  // Start-up can be asynchronous: the wasm page compiles and instantiates
  // its module and then runs the Haskell export from the RTS's
  // setImmediate; with the stable-haskell GHC the ghcjs bundle instantiates
  // its emscripten (C) part first and only then runs main.  So keep running
  // the page until it has drawn its first frame (and, for wasm, its start-up
  // promise has settled).
  const ready = page.context.confluenceReady;
  let pending = !!ready;
  if (ready) ready.catch((e) => errors.push(e)).finally(() => { pending = false; });
  const t0 = Date.now();
  for (;;) {
    await page.settle();
    if (errors.length || (!pending && page.frames.length > 0)) break;
    if (Date.now() - t0 > 120000) break;
    await new Promise((r) => setTimeout(r, 2));
  }
  const fail = (msg) => {
    console.log(page.log.map((l) => "  | " + l).join("\n"));
    throw new Error(`level ${n}: ${msg}`);
  };
  if (errors.length) fail(`start-up failed: ${errors[0]?.stack || errors[0]}`);
  const canvas = page.canvas();
  if (!canvas) fail("no <canvas id=\"confluence\">");
  const lines = [];
  const check = (what, hex, seen) => {
    const last = page.frames.length ? page.frames[page.frames.length - 1].toString(16) : null;
    lines.push(`level ${n} ${what} ${last}`);
    if (page.frames.length <= seen) fail(`${what}: nothing was drawn`);
    if (last !== hex) fail(`${what}: checksum ${last}, expected ${hex}`);
  };
  check("start", exp.start, 0);
  for (const t of exp.taps) {
    const seen = page.frames.length;
    const r = canvas.getBoundingClientRect();
    // The middle of logical pixel (x, y), in client coordinates.
    const ev = {
      type: "pointerdown",
      clientX: r.left + (t.x + 0.5) * r.width / canvas.width,
      clientY: r.top + (t.y + 0.5) * r.height / canvas.height,
      preventDefault() {},
    };
    for (const f of canvas.listeners.pointerdown || []) f(ev);
    await page.settle();
    check(`tap ${t.x} ${t.y}`, t.hex, seen);
  }
  return { lines, log: page.log };
}

const levels = parseExpected(fs.readFileSync(expectedFile, "utf8"));
if (levels.size === 0) throw new Error(`no levels in ${expectedFile}`);
const scripts = pageScripts(siteDir);
let first = true;
for (const [n, exp] of levels) {
  if (exp.start === null) throw new Error(`level ${n}: no start line`);
  const { lines, log } = await runLevel(scripts, n, exp);
  if (first) {
    // The platform facts and anything else the page logged.
    log.forEach((l) => console.error("  | " + l));
    first = false;
  }
  lines.forEach((l) => console.log(l));
}
console.log(`ok: ${levels.size} levels`);

// A minimal `wasi_snapshot_preview1` for running the confluence reactor in a
// browser.  The GHC RTS and wasi-libc only need a handful of calls: clocks,
// random bytes, stdout/stderr (sent to the console), and enough fd and
// environment answers for libc start-up.  Everything else is ENOSYS.
(() => {
  const ESUCCESS = 0, EBADF = 8, ENOSYS = 52, ESPIPE = 70;

  class WasiExit extends Error {
    constructor(code) { super(`wasm called proc_exit(${code})`); this.code = code; }
  }

  globalThis.makeWasiShim = (opts = {}) => {
    let memory = null;
    const view = () => new DataView(memory.buffer);
    const bytes = () => new Uint8Array(memory.buffer);
    // One streaming decoder per fd: a UTF-8 character can be split across
    // two writes.
    const decoders = { 1: new TextDecoder(), 2: new TextDecoder() };
    const pending = { 1: "", 2: "" };
    const writeLine = opts.writeLine ||
      ((fd, line) => (fd === 2 ? console.error : console.log)(line));

    const zeroSizes = (countPtr, sizePtr) => {
      view().setUint32(countPtr, 0, true);
      view().setUint32(sizePtr, 0, true);
      return ESUCCESS;
    };

    const impl = {
      args_sizes_get: zeroSizes,
      args_get: () => ESUCCESS,
      environ_sizes_get: zeroSizes,
      environ_get: () => ESUCCESS,

      // Clock ids: 0 realtime, 1 monotonic, 2/3 cpu time.
      clock_res_get(id, resPtr) {
        view().setBigUint64(resPtr, 1000n, true);
        return ESUCCESS;
      },
      clock_time_get(id, _precision, timePtr) {
        const ns = id === 0
          ? BigInt(Date.now()) * 1000000n
          : BigInt(Math.round(performance.now() * 1e6));
        view().setBigUint64(timePtr, ns, true);
        return ESUCCESS;
      },

      random_get(buf, len) {
        const b = bytes();
        // getRandomValues takes at most 64 KiB at a time.
        for (let o = 0; o < len; o += 65536) {
          crypto.getRandomValues(b.subarray(buf + o, buf + Math.min(len, o + 65536)));
        }
        return ESUCCESS;
      },

      fd_write(fd, iovs, iovsLen, nwrittenPtr) {
        if (fd !== 1 && fd !== 2) return EBADF;
        const v = view();
        let total = 0;
        for (let i = 0; i < iovsLen; i++) {
          const ptr = v.getUint32(iovs + 8 * i, true);
          const len = v.getUint32(iovs + 8 * i + 4, true);
          pending[fd] += decoders[fd].decode(bytes().slice(ptr, ptr + len), { stream: true });
          total += len;
        }
        let nl;
        while ((nl = pending[fd].indexOf("\n")) >= 0) {
          writeLine(fd, pending[fd].slice(0, nl));
          pending[fd] = pending[fd].slice(nl + 1);
        }
        v.setUint32(nwrittenPtr, total, true);
        return ESUCCESS;
      },
      fd_read(fd, _iovs, _iovsLen, nreadPtr) {
        if (fd !== 0) return EBADF;
        view().setUint32(nreadPtr, 0, true); // end of input
        return ESUCCESS;
      },
      // stdin/stdout/stderr are character devices that can't seek.
      fd_fdstat_get(fd, buf) {
        if (fd > 2) return EBADF;
        const v = view();
        v.setUint8(buf, 2); // __WASI_FILETYPE_CHARACTER_DEVICE
        v.setUint16(buf + 2, 0, true);
        const noSeekTell = ~((1n << 2n) | (1n << 5n)) & 0xffffffffffffffffn;
        v.setBigUint64(buf + 8, noSeekTell, true);
        v.setBigUint64(buf + 16, 0n, true);
        return ESUCCESS;
      },
      fd_seek: () => ESPIPE,
      fd_close: (fd) => (fd > 2 ? EBADF : ESUCCESS),
      // No preopened directories: EBADF ends wasi-libc's scan for them
      // (anything else makes its start-up abort).
      fd_prestat_get: () => EBADF,
      fd_prestat_dir_name: () => EBADF,
      sched_yield: () => ESUCCESS,
      proc_exit(code) { throw new WasiExit(code); },
    };

    const imports = new Proxy(impl, {
      get: (target, name) => (name in target ? target[name] : () => ENOSYS),
    });

    return {
      imports,
      setMemory(m) { memory = m; },
    };
  };
})();

{
  description = "Lazy Input for Haskell.nix";

  inputs = {
    ghc914-sh = {
      flake = false;
      # `stable-ghc-9.14-hn` is the latest `stable-ghc-9.14` plus the fixes this
      # repo needs that the stable branch does not have yet (the previous
      # history of this branch is kept as `stable-ghc-9.14-hn-old`).
      # stable-ghc-9.14 has since taken several of them in its own form (#196,
      # #197: the JS HEAP8/HEAPU8 exports, Apple ranlib wasm padding in
      # GHC.SysTools.Ar, the profiling library suffix, x86 PIC jump-table
      # shortcuts, PEi386 import symbol types, AVX for the vector Cmm).  What
      # -hn still adds:
      #
      #   * system-cxx-std-lib names `stdc++` as an extra library on GNU
      #     toolchains, so an external interpreter loading a C++-using
      #     package's archive gets the C++ runtime (th-dlls hung under wine
      #     on an unresolved `__cxa_guard_acquire`).
      #   * TimerManager: registering threads publish only evaluated timeout
      #     queues (GHC #9809, ghc!16863), so many threads registering
      #     timeouts at once no longer build thunk chains and blow up the heap.
      #     `modifyTimeouts` is OPAQUE so the optimiser cannot rewrite the
      #     pointer its CAS expects, which would livelock it
      #     (stable-haskell/ghc#201).
      #   * TimerManager: on x86_64 Linux cap each backend wait at one second
      #     so a GHC running under Rosetta cannot sit in an indefinite poll
      #     after consuming a suspension request (haskell.nix #2609).
      #   * RTS linker: the aarch64 ELF section/GOT pool, skipping libc.a, and
      #     the MinGW symbol exports time and unix need.
      #   * RTS linker: ELF sections whose file offset does not satisfy their
      #     alignment are copied into aligned storage rather than mmapped.
      #   * RTS linker: PEi386 resolves a DLL search path to an absolute path
      #     before AddDllDirectory, so DLLs beside the calling image are found.
      #   * RTS linker: Mach-O resolves x86_64 Darwin TLV relocations (C
      #     `_Thread_local`) instead of failing with "unknown relocation".
      #   * The units named on the command line reach the linker in sorted
      #     order, so linked outputs are reproducible (GHC #26838, cherry-picked
      #     from GHC master; the hadrian GHCs get it from
      #     overlays/patches/ghc/ghc-9.8-deterministic-preload-units.patch).
      #   * When a read from or write to the external interpreter throws, the
      #     interpreter lock is released, so once the interpreter has died
      #     the next splice fails instead of hanging (GHC #28243; the hadrian
      #     GHCs get it from
      #     overlays/patches/ghc/ghc-9.14-interpreter-unlock-on-failure.patch).
      #   * X86 NCG: Mach-O info tables stay in the same atom as their entry
      #     code (`.alt_entry`), so the linker cannot pad between them.
      #   * AArch64 NCG on Darwin: subsections via symbols are on, with each
      #     proc one atom (a linker-private `l..._dsp` label before its entry
      #     info table, `.alt_entry` info labels, jump tables in __text), so
      #     `ld -dead_strip` removes unused code (GHC #24962, haskell.nix
      #     #2735; the hadrian GHCs get it from
      #     overlays/patches/ghc/ghc-9.14-aarch64-darwin-subsections-via-symbols.patch).
      #   * `--abi-hash` does not claim an executable link (it stripped
      #     -dynamic on wasm and then rejected the dyn interfaces).
      #   * The dyn way defines DYNAMIC (as the prof way defines PROFILING), so
      #     the boot libraries' shared rts loads (`__fini_array_start`) while
      #     the vanilla rts that ghc links stays non-dynamic.
      #   * ghc-bin, the ghc-toolchain packages, rts-fs and system-cxx-std-lib
      #     declare licenses Cabal reads as BSD-3-Clause.  With none (or, for
      #     the cabal-version 2.0 system-cxx-std-lib, an SPDX name read as a
      #     legacy one) nixpkgs' check-meta counts them as unfree and refuses
      #     to evaluate them.
      #   * Triples whose OS is `wasip1` (nixpkgs' current spelling of the
      #     wasi32 target) parse as wasi, in configure and ghc-toolchain.
      url = "git+https://github.com/stable-haskell/ghc?ref=stable-ghc-9.14-hn";
    };
  };

  outputs = inputs: inputs;
}

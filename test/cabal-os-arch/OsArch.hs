{-# LANGUAGE CPP #-}
-- Compiles only if the os() and arch() conditionals Cabal evaluated for this
-- package agree with include/expected.h, which default.nix writes from the
-- nixpkgs host platform.
module OsArch (ok) where

#include "expected.h"

#if defined(CABAL_OS_LINUX) != defined(EXPECT_OS_LINUX)
#error "os(linux) disagrees with the host platform"
#endif
#if defined(CABAL_OS_ANDROID) != defined(EXPECT_OS_ANDROID)
#error "os(android) disagrees with the host platform"
#endif
#if defined(CABAL_OS_WINDOWS) != defined(EXPECT_OS_WINDOWS)
#error "os(windows) disagrees with the host platform"
#endif
#if defined(CABAL_OS_OSX) != defined(EXPECT_OS_OSX)
#error "os(osx) disagrees with the host platform"
#endif
#if defined(CABAL_OS_WASI) != defined(EXPECT_OS_WASI)
#error "os(wasi) disagrees with the host platform"
#endif
#if defined(CABAL_OS_GHCJS) != defined(EXPECT_OS_GHCJS)
#error "os(ghcjs) disagrees with the host platform"
#endif
#if defined(CABAL_ARCH_X86_64) != defined(EXPECT_ARCH_X86_64)
#error "arch(x86_64) disagrees with the host platform"
#endif
#if defined(CABAL_ARCH_I386) != defined(EXPECT_ARCH_I386)
#error "arch(i386) disagrees with the host platform"
#endif
#if defined(CABAL_ARCH_AARCH64) != defined(EXPECT_ARCH_AARCH64)
#error "arch(aarch64) disagrees with the host platform"
#endif
#if defined(CABAL_ARCH_ARM) != defined(EXPECT_ARCH_ARM)
#error "arch(arm) disagrees with the host platform"
#endif
#if defined(CABAL_ARCH_WASM32) != defined(EXPECT_ARCH_WASM32)
#error "arch(wasm32) disagrees with the host platform"
#endif
#if defined(CABAL_ARCH_JAVASCRIPT) != defined(EXPECT_ARCH_JAVASCRIPT)
#error "arch(javascript) disagrees with the host platform"
#endif

ok :: Bool
ok = True

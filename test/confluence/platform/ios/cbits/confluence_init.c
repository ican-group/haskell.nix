/* Starts the GHC runtime for a host that has no Haskell main (the iOS app,
 * or the CI driver).  Calling it again is harmless.  See confluence.h. */
#include <stddef.h>
#include "Rts.h"
#include "ghcversion.h"

void confluence_init(void)
{
  static int started = 0;
  if (started)
    return;
  started = 1;
  static char *args[] = { "confluence", NULL };
  int argc = 1;
  char **argv = args;
  RtsConfig conf = defaultRtsConfig;
#if defined(USE_LARGE_ADDRESS_SPACE) && __GLASGOW_HASKELL__ >= 910
  /* An RTS built with the large address space reserves 1 TB at start-up.
   * iOS refuses that, and the runtime exits with "memory allocation
   * failed".  haskell.nix builds its aarch64-darwin GHCs without it, but
   * GHC's own darwin builds have it.  1 GB is plenty for this game.  GHC
   * 9.10 added -xr; options in rts_opts are always accepted, as with
   * -with-rtsopts. */
  conf.rts_opts = "-xr1g";
#endif
  hs_init_ghc(&argc, &argv, conf);
}

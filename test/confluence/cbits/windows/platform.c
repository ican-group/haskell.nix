/* Low-level Windows calls for platform/windows/Platform.hs whose structs are
 * easier to read in C.  The simpler ones (RtlGetVersion,
 * QueryPerformanceCounter, BCryptGenRandom) are imported straight into
 * Haskell. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>

/* GetNativeSystemInfo reports the machine's real architecture even for a
 * process running under emulation (an x64 exe on ARM64 Windows). */
void confluence_native_system_info(uint32_t *out)
{
  SYSTEM_INFO si;
  GetNativeSystemInfo(&si);
  out[0] = si.wProcessorArchitecture;
  out[1] = si.dwNumberOfProcessors;
  out[2] = si.dwPageSize;
  out[3] = si.dwAllocationGranularity;
  out[4] = si.wProcessorLevel;
  out[5] = si.wProcessorRevision;
}

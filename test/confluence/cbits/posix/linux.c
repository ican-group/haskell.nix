/* Linux system calls for the `Platform` facts.  `struct utsname`,
 * `struct sysinfo` and `struct timespec` vary by libc and word size, so
 * these return plain values. */
#include <stdint.h>
#include <time.h>
#include <sys/utsname.h>
#include <sys/sysinfo.h>

static struct utsname uts;
static int have_uts = 0;

/* 0 sysname, 1 release, 2 machine, 3 version. */
const char *confluence_uname(int which)
{
  if (!have_uts) {
    if (uname(&uts) != 0)
      return "";
    have_uts = 1;
  }
  switch (which) {
  case 0: return uts.sysname;
  case 1: return uts.release;
  case 2: return uts.machine;
  default: return uts.version;
  }
}

int confluence_sysinfo(int64_t *uptime, uint64_t *totalram)
{
  struct sysinfo s;
  if (sysinfo(&s) != 0)
    return -1;
  *uptime = (int64_t)s.uptime;
  *totalram = (uint64_t)s.totalram * (uint64_t)s.mem_unit;
  return 0;
}

uint64_t confluence_monotonic_ns(void)
{
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
    return 0;
  return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}

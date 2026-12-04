/* Headless check of libconfluence.a through its C ABI (run on macOS in CI,
 * against the archive before its objects are retagged for iOS).
 *
 *   driver expected-selftest.txt > actual
 *
 * Replays the golden self-test file: for each "level <n> start" line it
 * starts level n, for each "level <n> tap <x> <y>" line it taps (and ticks
 * until the animation settles), and for "level <n> won" it reads the
 * result.  It prints each line with its own checksum of the rendered RGBA
 * frame (FNV-1a, as Confluence.Raster.checksum), so the output equals the
 * input exactly when this frontend agrees with the Haskell self-test.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "confluence.h"

static uint8_t frame[CONFLUENCE_FRAME_BYTES];

static uint32_t frame_checksum(void)
{
  memset(frame, 0, sizeof frame);
  confluence_render(frame);
  uint32_t h = 2166136261u;
  for (size_t i = 0; i < sizeof frame; i++) {
    h ^= frame[i];
    h *= 16777619u;
  }
  return h;
}

int main(int argc, char **argv)
{
  if (argc != 2) {
    fprintf(stderr, "usage: %s expected-selftest.txt\n", argv[0]);
    return 2;
  }
  FILE *in = fopen(argv[1], "r");
  if (!in) {
    perror(argv[1]);
    return 2;
  }

  confluence_init();
  fputs(confluence_facts(), stderr);

  char line[256];
  int current = -1;
  while (fgets(line, sizeof line, in)) {
    int n, x, y;
    char word[16];
    if (sscanf(line, "level %d %15s", &n, word) != 2) {
      fprintf(stderr, "unexpected line: %s", line);
      return 1;
    }
    if (strcmp(word, "start") == 0) {
      confluence_new(n);
      current = n;
      printf("level %d start %x\n", n, frame_checksum());
    } else if (n != current) {
      fprintf(stderr, "line for level %d before its start line\n", n);
      return 1;
    } else if (strcmp(word, "tap") == 0
               && sscanf(line, "level %*d tap %d %d", &x, &y) == 2) {
      confluence_tap(x, y);
      /* A tap on Release starts the animation: tick it to the end, as a
       * display link would. */
      for (int ticks = 0; confluence_animating(); ticks++) {
        if (ticks > 10000) {
          fprintf(stderr, "level %d: the animation never settles\n", n);
          return 1;
        }
        confluence_tick();
      }
      printf("level %d tap %d %d %x\n", n, x, y, frame_checksum());
    } else if (strcmp(word, "won") == 0) {
      printf("level %d won %s %x\n", n, confluence_won() ? "True" : "False",
             frame_checksum());
    } else {
      fprintf(stderr, "unexpected line: %s", line);
      return 1;
    }
  }
  fclose(in);
  return 0;
}

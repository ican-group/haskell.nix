/* C interface of libconfluence.a, the Confluence game core built for iOS.
 *
 * Call confluence_init() once before anything else (it calls hs_init for
 * you; a host that calls hs_init itself may skip it).  All calls must come
 * from one thread at a time -- the UI thread, in practice.
 *
 * The logical screen is CONFLUENCE_WIDTH x CONFLUENCE_HEIGHT pixels.  Taps
 * use those coordinates; scale touches from your view's size.
 */
#ifndef CONFLUENCE_H
#define CONFLUENCE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define CONFLUENCE_WIDTH  360
#define CONFLUENCE_HEIGHT 520
/* Bytes confluence_render writes: RGBA, 4 per pixel, rows top to bottom. */
#define CONFLUENCE_FRAME_BYTES (CONFLUENCE_WIDTH * CONFLUENCE_HEIGHT * 4)

/* Start the Haskell runtime (idempotent). */
void confluence_init(void);

/* Start (or restart) the game at a level (1, 2, ...). */
void confluence_new(int level);

/* A tap at (x, y) in logical pixels. */
void confluence_tap(int x, int y);

/* Advance the release animation one step.  Returns 1 while more ticks are
 * needed, 0 once it has settled. */
int confluence_tick(void);

/* 1 while the release animation is running (start ticking after a tap). */
int confluence_animating(void);

/* 1 once every seed of the level has bloomed. */
int confluence_won(void);

/* Draw the current frame into CONFLUENCE_FRAME_BYTES bytes of RGBA. */
void confluence_render(uint8_t *rgba);

/* Milliseconds between animation ticks. */
int confluence_tick_millis(void);

/* Platform facts from low-level calls, as "key: value" lines.  The string
 * belongs to the library and is valid until the next call. */
char *confluence_facts(void);

#ifdef __cplusplus
}
#endif

#endif /* CONFLUENCE_H */

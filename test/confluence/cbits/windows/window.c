/* The GDI side of frontend/windows/Main.hs: a window that shows the game's
 * 360x520 BGRA frame with StretchDIBits, and a headless round trip of a frame
 * through GDI memory DCs for the self-test.  The game itself stays in
 * Haskell: these functions call back through FunPtrs made with
 * `foreign import ccall "wrapper"`. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <windowsx.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define CF_W 360
#define CF_H 520
#define CF_TIMER 1

/* Return nonzero while the game is animating (and so needs ticks). */
typedef int (*cf_tap_fn)(int x, int y);
typedef int (*cf_tick_fn)(void);
/* Fill a CF_W x CF_H top-down BGRA buffer. */
typedef void (*cf_render_fn)(uint8_t *bgra);

static struct {
  cf_tap_fn tap;
  cf_tick_fn tick;
  cf_render_fn render;
  UINT tick_millis;
  uint8_t *pixels;
  int timer_on;
  HWND hwnd;
} cf;

/* A top-down (negative height) 32bpp DIB of the logical screen. */
static void cf_bitmap_info(BITMAPINFO *bmi)
{
  memset(bmi, 0, sizeof *bmi);
  bmi->bmiHeader.biSize = sizeof bmi->bmiHeader;
  bmi->bmiHeader.biWidth = CF_W;
  bmi->bmiHeader.biHeight = -CF_H;
  bmi->bmiHeader.biPlanes = 1;
  bmi->bmiHeader.biBitCount = 32;
  bmi->bmiHeader.biCompression = BI_RGB;
}

static void cf_animate(HWND hwnd, int on)
{
  if (on && !cf.timer_on) {
    cf.timer_on = SetTimer(hwnd, CF_TIMER, cf.tick_millis, NULL) != 0;
  } else if (!on && cf.timer_on) {
    KillTimer(hwnd, CF_TIMER);
    cf.timer_on = 0;
  }
}

static LRESULT CALLBACK cf_wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
  switch (msg) {
  case WM_LBUTTONDOWN: {
    /* Scale from the (resizable) client area to the logical screen.  Touch
     * and pen input arrive here too, as promoted mouse messages. */
    RECT rc;
    GetClientRect(hwnd, &rc);
    if (rc.right > 0 && rc.bottom > 0) {
      int x = GET_X_LPARAM(lp) * CF_W / rc.right;
      int y = GET_Y_LPARAM(lp) * CF_H / rc.bottom;
      cf_animate(hwnd, cf.tap(x, y));
      InvalidateRect(hwnd, NULL, FALSE);
    }
    return 0;
  }
  case WM_TIMER:
    if (wp == CF_TIMER) {
      cf_animate(hwnd, cf.tick());
      InvalidateRect(hwnd, NULL, FALSE);
    }
    return 0;
  case WM_PAINT: {
    PAINTSTRUCT ps;
    BITMAPINFO bmi;
    RECT rc;
    HDC dc = BeginPaint(hwnd, &ps);
    GetClientRect(hwnd, &rc);
    cf.render(cf.pixels);
    cf_bitmap_info(&bmi);
    SetStretchBltMode(dc, COLORONCOLOR);
    StretchDIBits(dc, 0, 0, rc.right, rc.bottom, 0, 0, CF_W, CF_H,
                  cf.pixels, &bmi, DIB_RGB_COLORS, SRCCOPY);
    EndPaint(hwnd, &ps);
    return 0;
  }
  case WM_ERASEBKGND:
    return 1; /* WM_PAINT covers the whole client area */
  case WM_DESTROY:
    cf_animate(hwnd, 0);
    PostQuitMessage(0);
    return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

/* Change the window title (e.g. when the level changes). */
void confluence_set_title(const wchar_t *title)
{
  if (cf.hwnd)
    SetWindowTextW(cf.hwnd, title);
}

/* Open the window and run the message loop until it is closed.  Returns the
 * WM_QUIT exit code, or -1 if the window could not be created. */
int confluence_run_window(const wchar_t *title, cf_tap_fn tap,
                          cf_tick_fn tick, cf_render_fn render,
                          unsigned tick_millis)
{
  static const wchar_t class_name[] = L"ConfluenceWindow";
  const DWORD style = WS_OVERLAPPEDWINDOW;
  HINSTANCE inst = GetModuleHandleW(NULL);
  WNDCLASSEXW wc;
  RECT rc = { 0, 0, CF_W, CF_H };
  MSG msg;

  cf.tap = tap;
  cf.tick = tick;
  cf.render = render;
  cf.tick_millis = tick_millis;
  cf.timer_on = 0;
  cf.pixels = calloc(CF_W * CF_H, 4);
  if (!cf.pixels)
    return -1;

  memset(&wc, 0, sizeof wc);
  wc.cbSize = sizeof wc;
  wc.style = CS_HREDRAW | CS_VREDRAW;
  wc.lpfnWndProc = cf_wndproc;
  wc.hInstance = inst;
  wc.hCursor = LoadCursorW(NULL, (LPCWSTR) IDC_ARROW);
  wc.hIcon = LoadIconW(NULL, (LPCWSTR) IDI_APPLICATION);
  wc.lpszClassName = class_name;
  if (!RegisterClassExW(&wc))
    goto fail;

  /* Size the window so that its client area is the logical screen. */
  AdjustWindowRectEx(&rc, style, FALSE, 0);
  cf.hwnd = CreateWindowExW(0, class_name, title, style,
                            CW_USEDEFAULT, CW_USEDEFAULT,
                            rc.right - rc.left, rc.bottom - rc.top,
                            NULL, NULL, inst, NULL);
  if (!cf.hwnd) {
    UnregisterClassW(class_name, inst);
    goto fail;
  }
  ShowWindow(cf.hwnd, SW_SHOWNORMAL);
  UpdateWindow(cf.hwnd);

  while (GetMessageW(&msg, NULL, 0, 0) > 0) {
    TranslateMessage(&msg);
    DispatchMessageW(&msg);
  }
  cf.hwnd = NULL;
  UnregisterClassW(class_name, inst);
  free(cf.pixels);
  cf.pixels = NULL;
  return (int) msg.wParam;

fail:
  free(cf.pixels);
  cf.pixels = NULL;
  return -1;
}

/* The self-test's GDI round trip, with no window: render into a DIB section
 * selected into memory DC `a`, BitBlt it into a second DIB section in memory
 * DC `b`, then read `b` back with GetDIBits into `out` (CF_W x CF_H top-down
 * BGRA).  Returns 0 on success, or the number of the step that failed. */
int confluence_gdi_roundtrip(cf_render_fn render, uint8_t *out)
{
  BITMAPINFO bmi;
  HDC a = NULL, b = NULL;
  HBITMAP ba = NULL, bb = NULL;
  HGDIOBJ olda = NULL, oldb = NULL;
  void *abits = NULL, *bbits = NULL;
  int rc = 0;

  cf_bitmap_info(&bmi);
  if (!(a = CreateCompatibleDC(NULL)) || !(b = CreateCompatibleDC(NULL))) {
    rc = 1; goto done;
  }
  ba = CreateDIBSection(a, &bmi, DIB_RGB_COLORS, &abits, NULL, 0);
  bb = CreateDIBSection(b, &bmi, DIB_RGB_COLORS, &bbits, NULL, 0);
  if (!ba || !bb || !abits || !bbits) {
    rc = 2; goto done;
  }
  olda = SelectObject(a, ba);
  oldb = SelectObject(b, bb);

  render((uint8_t *) abits);
  GdiFlush(); /* before GDI touches memory we wrote directly */
  if (!BitBlt(b, 0, 0, CF_W, CF_H, a, 0, 0, SRCCOPY)) {
    rc = 3; goto done;
  }
  GdiFlush();

  /* GetDIBits wants the bitmap not to be selected into a DC. */
  SelectObject(b, oldb);
  oldb = NULL;
  if (GetDIBits(b, bb, 0, CF_H, out, &bmi, DIB_RGB_COLORS) != CF_H)
    rc = 4;

done:
  if (olda) SelectObject(a, olda);
  if (oldb) SelectObject(b, oldb);
  if (ba) DeleteObject(ba);
  if (bb) DeleteObject(bb);
  if (a) DeleteDC(a);
  if (b) DeleteDC(b);
  return rc;
}

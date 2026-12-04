/* Terminal helpers for the posix frontend (Linux, macOS and Android).
 * `struct termios` and `struct winsize` differ between libcs and
 * architectures, so Haskell only sees plain ints. */
#include <termios.h>
#include <sys/ioctl.h>
#include <unistd.h>

static struct termios saved;
static int have_saved = 0;

/* Save the settings for confluence_term_restore. */
int confluence_term_save(int fd)
{
  if (tcgetattr(fd, &saved) != 0)
    return -1;
  have_saved = 1;
  return 0;
}

/* Raw input: no echo, no line editing, no signals from Ctrl-C/Ctrl-Z (the
 * frontend reads Ctrl-C as a byte and quits cleanly).  Output processing is
 * left on. */
int confluence_term_raw(int fd)
{
  struct termios t;
  if (tcgetattr(fd, &t) != 0)
    return -1;
  t.c_iflag &= ~(BRKINT | ICRNL | INPCK | ISTRIP | IXON);
  t.c_lflag &= ~(ECHO | ICANON | ISIG | IEXTEN);
  t.c_cflag |= CS8;
  t.c_cc[VMIN] = 1;
  t.c_cc[VTIME] = 0;
  /* TCSANOW, not TCSAFLUSH: keep input that is already queued. */
  return tcsetattr(fd, TCSANOW, &t);
}

int confluence_term_restore(int fd)
{
  if (!have_saved)
    return 0;
  return tcsetattr(fd, TCSANOW, &saved);
}

int confluence_term_size(int fd, int *cols, int *rows)
{
  struct winsize w;
  if (ioctl(fd, TIOCGWINSZ, &w) != 0)
    return -1;
  *cols = w.ws_col;
  *rows = w.ws_row;
  return 0;
}

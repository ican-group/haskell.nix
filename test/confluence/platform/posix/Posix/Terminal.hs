{-# LANGUAGE ForeignFunctionInterface #-}
-- | Shared posix terminal support (Linux, macOS and Android): raw mode via
-- termios, the size via ioctl(TIOCGWINSZ), the alternate screen and xterm
-- SGR mouse reporting.  The struct work is in cbits/posix/terminal.c.
module Posix.Terminal
  ( isTerminal
  , terminalSize
  , withTerminal
  ) where

import Control.Exception (bracket_)
import Foreign.C.Types (CInt (..))
import Foreign.Marshal.Alloc (alloca)
import Foreign.Ptr (Ptr)
import Foreign.Storable (peek)
import System.IO

foreign import ccall unsafe "confluence_term_save"
  c_term_save :: CInt -> IO CInt
foreign import ccall unsafe "confluence_term_raw"
  c_term_raw :: CInt -> IO CInt
foreign import ccall unsafe "confluence_term_restore"
  c_term_restore :: CInt -> IO CInt
foreign import ccall unsafe "confluence_term_size"
  c_term_size :: CInt -> Ptr CInt -> Ptr CInt -> IO CInt
foreign import ccall unsafe "isatty"
  c_isatty :: CInt -> IO CInt

-- | Whether both stdin and stdout are terminals.
isTerminal :: IO Bool
isTerminal = do
  i <- c_isatty 0
  o <- c_isatty 1
  return (i /= 0 && o /= 0)

-- | (columns, rows) of the terminal on stdout, from ioctl(TIOCGWINSZ).
terminalSize :: IO (Maybe (Int, Int))
terminalSize = alloca $ \pc -> alloca $ \pr -> do
  r <- c_term_size 1 pc pr
  if r /= 0 then return Nothing else do
    c <- peek pc
    rw <- peek pr
    return $ if c <= 0 || rw <= 0 then Nothing
      else Just (fromIntegral c, fromIntegral rw)

-- | Run the action with the terminal in raw mode, on the alternate screen,
-- with the cursor hidden and SGR mouse reporting on.  All of it is undone
-- when the action ends, also by an exception (an external SIGINT reaches
-- the main thread as 'UserInterrupt').  In raw mode Ctrl-C is just the byte
-- 3, which the caller reads as a request to quit.
withTerminal :: IO a -> IO a
withTerminal act = bracket_ enter leave act
  where
    enter = do
      _ <- c_term_save 0
      -- The first change through a Handle makes base save the settings
      -- too, and the RTS puts those back at exit: so let it see the
      -- original ones, before raw mode.
      hSetBinaryMode stdin True
      hSetBuffering stdin NoBuffering
      _ <- c_term_raw 0
      hSetEncoding stdout utf8
      hSetBuffering stdout (BlockBuffering Nothing)
      hPutStr stdout (altScreenOn ++ hideCursor ++ mouseOn ++ "\ESC[2J")
      hFlush stdout
    leave = do
      hPutStr stdout ("\ESC[0m" ++ mouseOff ++ showCursor ++ altScreenOff)
      hFlush stdout
      _ <- c_term_restore 0
      return ()

altScreenOn, altScreenOff, hideCursor, showCursor, mouseOn, mouseOff :: String
altScreenOn = "\ESC[?1049h"
altScreenOff = "\ESC[?1049l"
hideCursor = "\ESC[?25l"
showCursor = "\ESC[?25h"
-- 1000: report button presses and releases; 1006: in the SGR encoding
-- (`ESC [ < b ; x ; y M`), which has no 223-column limit.
mouseOn = "\ESC[?1000h\ESC[?1006h"
mouseOff = "\ESC[?1006l\ESC[?1000l"

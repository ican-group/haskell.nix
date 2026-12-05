{-# LANGUAGE ForeignFunctionInterface #-}
-- | The C ABI of the iOS library (see include/confluence.h).  The host
-- calls @confluence_init@ (or @hs_init@) once, then drives one game.
--
-- The game lives in a process-wide handle: an iOS app shows one board.
module Exports () where

import Control.Monad (when)
import Data.IORef
import Data.Word (Word8)
import Foreign.C.String (CString, newCString)
import Foreign.C.Types (CInt(..))
import Foreign.Marshal.Alloc (free)
import Foreign.Ptr (Ptr, nullPtr)
import System.IO.Unsafe (unsafePerformIO)
import Confluence.App
import Confluence.Game (animating, won)
import Confluence.Raster (PixelFormat(..))
import qualified Platform

{-# NOINLINE appRef #-}
appRef :: IORef (Maybe App)
appRef = unsafePerformIO (newIORef Nothing)

{-# NOINLINE factsRef #-}
factsRef :: IORef CString
factsRef = unsafePerformIO (newIORef nullPtr)

withApp :: a -> (App -> IO a) -> IO a
withApp def k = readIORef appRef >>= maybe (return def) k

fromBool :: Bool -> CInt
fromBool b = if b then 1 else 0

-- | Start (or restart) the game at the given level.
confluenceNew :: CInt -> IO ()
confluenceNew lvl = appNew (fromIntegral lvl) >>= writeIORef appRef . Just

-- | A tap at (x, y) in the 360x520 logical screen.
confluenceTap :: CInt -> CInt -> IO ()
confluenceTap x y = withApp () $ \a -> appTap a (fromIntegral x) (fromIntegral y)

-- | Advance the animation by one step; 1 while it still needs ticks.
confluenceTick :: IO CInt
confluenceTick = withApp 0 $ \a -> fromBool <$> appTick a

-- | 1 while the release animation runs (the host should be ticking).
confluenceAnimating :: IO CInt
confluenceAnimating = withApp 0 $ \a -> fromBool . animating <$> appGame a

confluenceWon :: IO CInt
confluenceWon = withApp 0 $ \a -> fromBool . won <$> appGame a

-- | Draw the frame into 360*520*4 bytes of RGBA.
confluenceRender :: Ptr Word8 -> IO ()
confluenceRender p = when (p /= nullPtr) $ withApp () $ \a -> appRender a RGBA p

-- | Milliseconds the host should wait between ticks.
confluenceTickMillis :: IO CInt
confluenceTickMillis = return (fromIntegral tickMillis)

-- | The platform facts as "key: value" lines.  The string belongs to the
-- library and stays valid until the next call.
confluenceFacts :: IO CString
confluenceFacts = do
  fs <- Platform.facts
  s <- newCString $ unlines $
         ("platform: " ++ Platform.platformName) : [ k ++ ": " ++ v | (k, v) <- fs ]
  old <- atomicModifyIORef' factsRef (\o -> (s, o))
  when (old /= nullPtr) $ free old
  return s

foreign export ccall "confluence_new"         confluenceNew        :: CInt -> IO ()
foreign export ccall "confluence_tap"         confluenceTap        :: CInt -> CInt -> IO ()
foreign export ccall "confluence_tick"        confluenceTick       :: IO CInt
foreign export ccall "confluence_animating"   confluenceAnimating  :: IO CInt
foreign export ccall "confluence_won"         confluenceWon        :: IO CInt
foreign export ccall "confluence_render"      confluenceRender     :: Ptr Word8 -> IO ()
foreign export ccall "confluence_tick_millis" confluenceTickMillis :: IO CInt
foreign export ccall "confluence_facts"       confluenceFacts      :: IO CString

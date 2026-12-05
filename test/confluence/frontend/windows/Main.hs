{-# LANGUAGE ForeignFunctionInterface #-}
-- | The Windows frontend: a GDI window (cbits/windows/window.c) showing the
-- shared software renderer's BGRA frame.
--
-- > confluence.exe [level]       open the window
-- > confluence.exe --facts       print the platform facts
-- > confluence.exe --gdi-selftest
--
-- @--gdi-selftest@ draws level 1 into a GDI DIB section, copies it through a
-- second memory DC, reads it back with @GetDIBits@ and prints the checksum of
-- the result (converted to RGBA) as the self-test's @level 1 start@ line.
module Main (main) where

import Control.Monad (when)
import Data.IORef
import Data.Word (Word8)
import Foreign.C.String (CWString, withCWString)
import Foreign.C.Types (CInt(..), CUInt(..))
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Ptr (FunPtr, Ptr, freeHaskellFunPtr)
import Foreign.Storable (peekByteOff, pokeByteOff)
import Numeric (showHex)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.IO
import Text.Read (readMaybe)

import Confluence.App
import Confluence.Game (animating, level, newGame)
import Confluence.Raster (PixelFormat(..), checksum, frameBytes, renderInto)
import qualified Platform

type TapFn = CInt -> CInt -> IO CInt
type TickFn = IO CInt
type RenderFn = Ptr Word8 -> IO ()

foreign import ccall "wrapper" mkTap :: TapFn -> IO (FunPtr TapFn)
foreign import ccall "wrapper" mkTick :: TickFn -> IO (FunPtr TickFn)
foreign import ccall "wrapper" mkRender :: RenderFn -> IO (FunPtr RenderFn)

-- Safe: the message loop calls back into Haskell.
foreign import ccall safe "confluence_run_window"
  c_runWindow :: CWString -> FunPtr TapFn -> FunPtr TickFn -> FunPtr RenderFn
              -> CUInt -> IO CInt

foreign import ccall safe "confluence_gdi_roundtrip"
  c_gdiRoundtrip :: FunPtr RenderFn -> Ptr Word8 -> IO CInt

foreign import ccall unsafe "confluence_set_title"
  c_setTitle :: CWString -> IO ()

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--facts"] -> Platform.facts >>= printFacts stdout
    ["--gdi-selftest"] -> gdiSelfTest
    [n] | Just lvl <- readMaybe n, lvl >= 1 -> runWindow lvl
    [] -> do
      e <- Platform.entropy
      runWindow (1 + fromIntegral (e `mod` 50))
    _ -> do
      hPutStrLn stderr "usage: confluence.exe [level | --facts | --gdi-selftest]"
      exitFailure

printFacts :: Handle -> [(String, String)] -> IO ()
printFacts h fs = do
  hPutStrLn h ("platform: " ++ Platform.platformName)
  mapM_ (\(k, v) -> hPutStrLn h ("  " ++ k ++ ": " ++ v)) fs

runWindow :: Int -> IO ()
runWindow lvl = do
  fs <- Platform.facts
  printFacts stderr fs
  app <- appNew lvl
  let fact k = maybe "?" id (lookup k fs)
      titleFor l = "Confluence - level " ++ show l ++ " - "
        ++ Platform.platformName ++ " " ++ fact "RtlGetVersion" ++ ", "
        ++ fact "GetNativeSystemInfo architecture" ++ ", "
        ++ fact "GetNativeSystemInfo processors" ++ " CPUs"
  shown <- newIORef lvl
  let animatingNow = do
        l <- level <$> appGame app
        old <- readIORef shown
        when (l /= old) $ do
          writeIORef shown l
          withCWString (titleFor l) c_setTitle
        g <- appGame app
        return (if animating g then 1 else 0)
  tapF <- mkTap (\x y -> appTap app (fromIntegral x) (fromIntegral y) >> animatingNow)
  tickF <- mkTick (appTick app >> animatingNow)
  renderF <- mkRender (appRender app BGRA)
  rc <- withCWString (titleFor lvl) $ \t ->
    c_runWindow t tapF tickF renderF (fromIntegral tickMillis)
  freeHaskellFunPtr tapF
  freeHaskellFunPtr tickF
  freeHaskellFunPtr renderF
  when (rc < 0) $ do
    hPutStrLn stderr "confluence: could not create the window"
    exitFailure

gdiSelfTest :: IO ()
gdiSelfTest = do
  renderF <- mkRender (\p -> renderInto BGRA p (newGame 1))
  allocaBytes frameBytes $ \out -> do
    -- Start from a known value so that rows GDI did not write show up.
    mapM_ (\i -> pokeByteOff out i (0 :: Word8)) [0 .. frameBytes - 1]
    rc <- c_gdiRoundtrip renderF out
    freeHaskellFunPtr renderF
    when (rc /= 0) $ do
      hPutStrLn stderr ("confluence: GDI round trip failed at step " ++ show rc)
      exitFailure
    -- BGRA -> RGBA.  GDI leaves the alpha byte of a 32bpp BI_RGB DIB
    -- unspecified, and the renderer always writes 255 there.
    mapM_ (\o -> do
             b <- peekByteOff out o :: IO Word8
             r <- peekByteOff out (o + 2) :: IO Word8
             pokeByteOff out o r
             pokeByteOff out (o + 2) b
             pokeByteOff out (o + 3) (255 :: Word8))
          [0, 4 .. frameBytes - 4]
    c <- checksum out frameBytes
    putStrLn ("level 1 start " ++ showHex c "")

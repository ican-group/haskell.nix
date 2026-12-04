{-# LANGUAGE ForeignFunctionInterface #-}
-- | The JNI entry points of @libconfluence.so@, for the Kotlin class
-- @org.haskell.confluence.Native@ (hosts/android).  Each one is a plain
-- @foreign export ccall@ whose name follows the JNI naming scheme, so the
-- JVM finds it with no C glue and no @RegisterNatives@.  The only C is
-- @JNI_OnLoad@ (onload.c), which starts the RTS when the library is loaded.
--
-- Every @Native@ method is a @\@JvmStatic external fun@, so each export
-- takes the @JNIEnv*@ and the @jclass@ first.
module Exports () where

import Control.Exception (finally)
import Control.Monad (forM_)
import Data.IORef
import Data.Int (Int32)
import Data.Word (Word8, Word32)
import Foreign.C.String (CString, withCString)
import Foreign.C.Types (CInt (..))
import Foreign.Marshal.Alloc (alloca, allocaBytes)
import Foreign.Marshal.Utils (copyBytes)
import Foreign.Ptr (Ptr, plusPtr)
import Foreign.Storable (peek, peekByteOff)
import System.IO.Unsafe (unsafePerformIO)
import Confluence.App
import Confluence.Game (animating)
import Confluence.Raster (PixelFormat (..), frameBytes)
import Confluence.Scene (screenW, screenH)
import qualified Platform

type JNIEnv = Ptr ()
type JClass = Ptr ()
type JObject = Ptr ()
type JBoolean = Word8
type JInt = Int32

-- liblog (extra-libraries: log).
foreign import ccall unsafe "__android_log_write"
  c_log_write :: CInt -> CString -> CString -> IO CInt

-- libjnigraphics (extra-libraries: jnigraphics), android/bitmap.h.
foreign import ccall unsafe "AndroidBitmap_getInfo"
  c_bitmap_getInfo :: JNIEnv -> JObject -> Ptr () -> IO CInt
foreign import ccall unsafe "AndroidBitmap_lockPixels"
  c_bitmap_lockPixels :: JNIEnv -> JObject -> Ptr (Ptr Word8) -> IO CInt
foreign import ccall unsafe "AndroidBitmap_unlockPixels"
  c_bitmap_unlockPixels :: JNIEnv -> JObject -> IO CInt

-- | The one game this process shows.
theApp :: IORef (Maybe App)
theApp = unsafePerformIO (newIORef Nothing)
{-# NOINLINE theApp #-}

logInfo :: String -> IO ()
logInfo msg =
  withCString "confluence" $ \tag -> withCString msg $ \m ->
    () <$ c_log_write 4 tag m -- ANDROID_LOG_INFO

startLevel :: Int -> IO App
startLevel lvl = do
  app <- appNew lvl
  writeIORef theApp (Just app)
  logInfo ("level " ++ show lvl)
  return app

getApp :: IO App
getApp = readIORef theApp >>= maybe (startLevel 1) return

-- | @Native.new(level)@: start a new game.  A level below 1 picks one
-- from 'Platform.entropy'.  Also logs the platform facts.
foreign export ccall "Java_org_haskell_confluence_Native_new"
  jniNew :: JNIEnv -> JClass -> JInt -> IO ()
jniNew :: JNIEnv -> JClass -> JInt -> IO ()
jniNew _ _ lvl = do
  fs <- Platform.facts
  forM_ fs $ \(k, v) -> logInfo (k ++ ": " ++ v)
  l <- if lvl >= 1 then return (fromIntegral lvl)
         else (\w -> 1 + fromIntegral (w `mod` (50 :: Word32))) <$> Platform.entropy
  () <$ startLevel l

-- | @Native.tap(x, y)@, in the 360x520 screen's pixels; true when the
-- tap started an animation (Release), which then needs ticks.
foreign export ccall "Java_org_haskell_confluence_Native_tap"
  jniTap :: JNIEnv -> JClass -> JInt -> JInt -> IO JBoolean
jniTap :: JNIEnv -> JClass -> JInt -> JInt -> IO JBoolean
jniTap _ _ x y = do
  app <- getApp
  appTap app (fromIntegral x) (fromIntegral y)
  jbool . animating <$> appGame app

-- | @Native.tick()@: advance the animation; true while it needs more ticks.
foreign export ccall "Java_org_haskell_confluence_Native_tick"
  jniTick :: JNIEnv -> JClass -> IO JBoolean
jniTick :: JNIEnv -> JClass -> IO JBoolean
jniTick _ _ = do
  app <- getApp
  jbool <$> appTick app

jbool :: Bool -> JBoolean
jbool b = if b then 1 else 0

-- | @Native.render(bitmap)@: draw into a 360x520 ARGB_8888
-- @android.graphics.Bitmap@ (RGBA bytes in memory).  False if the bitmap
-- has another size or format, or cannot be locked.
foreign export ccall "Java_org_haskell_confluence_Native_render"
  jniRender :: JNIEnv -> JClass -> JObject -> IO JBoolean
jniRender :: JNIEnv -> JClass -> JObject -> IO JBoolean
jniRender env _ bitmap = do
  app <- getApp
  -- AndroidBitmapInfo: uint32 width, height, stride; int32 format; uint32 flags.
  allocaBytes 20 $ \info -> do
    r <- c_bitmap_getInfo env bitmap info
    w <- peekByteOff info 0 :: IO Word32
    h <- peekByteOff info 4 :: IO Word32
    stride <- peekByteOff info 8 :: IO Word32
    fmt <- peekByteOff info 12 :: IO Int32
    let rowBytes = screenW * 4
    if r /= 0 || fromIntegral w /= screenW || fromIntegral h /= screenH
         || fmt /= 1 -- ANDROID_BITMAP_FORMAT_RGBA_8888
         || fromIntegral stride < rowBytes
      then return 0
      else alloca $ \pp -> do
        l <- c_bitmap_lockPixels env bitmap pp
        if l /= 0 then return 0 else do
          pixels <- peek pp
          (if fromIntegral stride == rowBytes
             then appRender app RGBA pixels
             else allocaBytes frameBytes $ \tmp -> do
               appRender app RGBA tmp
               forM_ [0 .. screenH - 1] $ \row ->
                 copyBytes (pixels `plusPtr` (row * fromIntegral stride))
                           (tmp `plusPtr` (row * rowBytes)) rowBytes)
            `finally` c_bitmap_unlockPixels env bitmap
          return 1

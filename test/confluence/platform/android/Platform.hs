{-# LANGUAGE ForeignFunctionInterface #-}
-- | Android (Bionic): facts from system properties
-- (@__system_property_get@), @clock_gettime@ and @getrandom@, all from
-- libc.  The facts are also written to logcat with @__android_log_write@.
--
-- liblog only exists as a shared library, and the android exes are linked
-- statically (so that qemu can run them), so this module finds
-- @__android_log_write@ with @dlopen@/@dlsym@ at run time instead of
-- linking it.  In a static exe that lookup fails and the facts only go to
-- stderr; in @libconfluence.so@ inside an app it succeeds.  The JNI
-- library (@confluence:jni@, platform/android/jni) links liblog directly.
module Platform (platformName, facts, entropy) where

import Control.Monad (forM_, void)
import Data.Bits (shiftL, (.|.))
import Data.Word (Word8, Word32, Word64)
import Foreign.C.String (CString, peekCString, withCString)
import Foreign.C.Types (CInt (..), CLong (..), CSize (..), CUInt (..))
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Marshal.Array (peekArray)
import Foreign.Ptr (FunPtr, Ptr, castPtrToFunPtr, nullPtr)
import Foreign.Storable (peekElemOff, sizeOf)
import Numeric (showHex)
import System.Posix.Types (CSsize (..))

-- | Bionic's PROP_VALUE_MAX (sys/system_properties.h).
propValueMax :: Int
propValueMax = 92

foreign import ccall unsafe "__system_property_get"
  c_system_property_get :: CString -> CString -> IO CInt
-- struct timespec is { time_t; long } and time_t is a long on Bionic, so
-- it is two C longs on both 32-bit and 64-bit Android.
foreign import ccall unsafe "clock_gettime"
  c_clock_gettime :: CInt -> Ptr CLong -> IO CInt
foreign import ccall unsafe "getrandom"
  c_getrandom :: Ptr Word8 -> CSize -> CUInt -> IO CSsize
foreign import ccall unsafe "dlopen"
  c_dlopen :: CString -> CInt -> IO (Ptr ())
foreign import ccall unsafe "dlsym"
  c_dlsym :: Ptr () -> CString -> IO (Ptr ())

type LogWrite = CInt -> CString -> CString -> IO CInt
foreign import ccall "dynamic"
  callLogWrite :: FunPtr LogWrite -> LogWrite

platformName :: String
platformName = "android"

facts :: IO [(String, String)]
facts = do
  model <- property "ro.product.model"
  release <- property "ro.build.version.release"
  sdk <- property "ro.build.version.sdk"
  abi <- property "ro.product.cpu.abi"
  mono <- monotonicNs
  rnd <- getRandom
  logger <- logWriter
  let fs =
        [ ("ro.product.model", model)
        , ("ro.build.version.release", release)
        , ("ro.build.version.sdk", sdk)
        , ("ro.product.cpu.abi", abi)
        , ("clock_gettime MONOTONIC", maybe "failed" seconds mono)
        , ("getrandom", maybe "failed" (\w -> "0x" ++ showHex w "") rnd)
        , ("__android_log_write", maybe "unavailable (static exe)" (const "logcat tag confluence") logger)
        ]
  forM_ logger $ \write -> forM_ fs $ \(k, v) -> write (k ++ ": " ++ v)
  return fs

-- | Four bytes from getrandom(2); the monotonic clock if that fails.
entropy :: IO Word32
entropy = do
  r <- getRandom
  case r of
    Just w -> return w
    Nothing -> maybe 1 fromIntegral <$> monotonicNs

-- | A system property, or "(unset)" when it is unset or there is no
-- property area at all (a static exe under qemu).
property :: String -> IO String
property name =
  withCString name $ \k -> allocaBytes propValueMax $ \v -> do
    n <- c_system_property_get k v
    if n <= 0 then return "(unset)" else peekCString v

monotonicNs :: IO (Maybe Word64)
monotonicNs =
  allocaBytes (2 * sizeOf (0 :: CLong)) $ \ts -> do
    r <- c_clock_gettime 1 ts -- CLOCK_MONOTONIC
    if r /= 0 then return Nothing else do
      s <- peekElemOff ts 0
      ns <- peekElemOff ts 1
      return (Just (fromIntegral s * 1000000000 + fromIntegral ns))

getRandom :: IO (Maybe Word32)
getRandom =
  allocaBytes 4 $ \p -> do
    n <- c_getrandom p 4 0
    if n /= 4 then return Nothing else do
      bs <- peekArray 4 p
      return (Just (foldl (\acc b -> (acc `shiftL` 8) .|. fromIntegral b) 0 bs))

-- | Bionic's RTLD_NOW (dlfcn.h): 2 on 64-bit Android, 0 on 32-bit (where 2
-- is RTLD_GLOBAL).
rtldNow :: CInt
rtldNow = if sizeOf (nullPtr :: Ptr ()) == 8 then 2 else 0

-- | @__android_log_write(ANDROID_LOG_INFO, "confluence", msg)@, looked up
-- in liblog.so at run time.
logWriter :: IO (Maybe (String -> IO ()))
logWriter = do
  h <- withCString "liblog.so" $ \n -> c_dlopen n rtldNow
  if h == nullPtr then return Nothing else do
    f <- withCString "__android_log_write" (c_dlsym h)
    if f == nullPtr then return Nothing else do
      let write = callLogWrite (castPtrToFunPtr f)
      return $ Just $ \msg ->
        withCString "confluence" $ \tag -> withCString msg $ \m ->
          void (write 4 tag m) -- ANDROID_LOG_INFO

seconds :: Word64 -> String
seconds ns = show (ns `div` 1000000000) ++ "." ++ pad (show ((ns `mod` 1000000000) `div` 1000000)) ++ " s"
  where pad s = replicate (3 - length s) '0' ++ s

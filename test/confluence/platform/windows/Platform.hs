{-# LANGUAGE ForeignFunctionInterface #-}
-- | Platform facts from low-level Win32 APIs:
--
--   * @GetNativeSystemInfo@ (kernel32, through a small C helper in
--     @cbits/windows/platform.c@): processor architecture and count;
--   * @RtlGetVersion@ (ntdll): the real OS version (unlike @GetVersionEx@ it
--     is not shimmed by the application manifest);
--   * @QueryPerformanceCounter@ / @QueryPerformanceFrequency@ (kernel32);
--   * @BCryptGenRandom@ (bcrypt) with the system-preferred RNG, for 'entropy'.
--
-- Every target is x86_64, where @ccall@ and @stdcall@ are the same
-- convention.
module Platform (platformName, facts, entropy) where

import Control.Monad (unless)
import Data.Int (Int32, Int64)
import Data.Word (Word8, Word16, Word32)
import Foreign.C.Types (CInt(..))
import Foreign.Marshal.Alloc (alloca, allocaBytes)
import Foreign.Marshal.Array (allocaArray, peekArray)
import Foreign.Ptr (Ptr, castPtr, nullPtr)
import Foreign.Storable (peek, peekByteOff, pokeByteOff)
import Numeric (showHex)

foreign import ccall unsafe "confluence_native_system_info"
  c_nativeSystemInfo :: Ptr Word32 -> IO ()

-- NTSTATUS RtlGetVersion(PRTL_OSVERSIONINFOW)
foreign import ccall unsafe "RtlGetVersion"
  c_RtlGetVersion :: Ptr Word8 -> IO Int32

-- BOOL QueryPerformanceCounter(LARGE_INTEGER *)
foreign import ccall unsafe "QueryPerformanceCounter"
  c_QueryPerformanceCounter :: Ptr Int64 -> IO CInt

-- BOOL QueryPerformanceFrequency(LARGE_INTEGER *)
foreign import ccall unsafe "QueryPerformanceFrequency"
  c_QueryPerformanceFrequency :: Ptr Int64 -> IO CInt

-- NTSTATUS BCryptGenRandom(BCRYPT_ALG_HANDLE, PUCHAR, ULONG, ULONG)
foreign import ccall unsafe "BCryptGenRandom"
  c_BCryptGenRandom :: Ptr () -> Ptr Word8 -> Word32 -> Word32 -> IO Int32

platformName :: String
platformName = "windows"

facts :: IO [(String, String)]
facts = do
  info <- allocaArray 6 $ \p -> c_nativeSystemInfo p >> peekArray 6 p
  let field i = info !! i
  ver <- osVersion
  freq <- qpc c_QueryPerformanceFrequency
  count <- qpc c_QueryPerformanceCounter
  return
    [ ("GetNativeSystemInfo architecture", archName (field 0))
    , ("GetNativeSystemInfo processors", show (field 1))
    , ("GetNativeSystemInfo page size", show (field 2))
    , ("GetNativeSystemInfo allocation granularity", show (field 3))
    , ("GetNativeSystemInfo processor level/revision"
      , show (field 4) ++ "/" ++ showHex (fromIntegral (field 5) :: Word16) "")
    , ("RtlGetVersion", ver)
    , ("QueryPerformanceFrequency", show freq ++ " Hz")
    , ("QueryPerformanceCounter", show count
        ++ (if freq > 0
              then " (" ++ show (count `div` freq) ++ " s since boot)"
              else ""))
    ]

-- | PROCESSOR_ARCHITECTURE_* values.
archName :: Word32 -> String
archName n = case n of
  0  -> "x86"
  5  -> "ARM"
  6  -> "IA64"
  9  -> "x64"
  12 -> "ARM64"
  _  -> "unknown (" ++ show n ++ ")"

-- | major.minor.build from an RTL_OSVERSIONINFOW (276 bytes: the size, the
-- three version numbers, the platform id and a 128-WCHAR service pack name).
osVersion :: IO String
osVersion = allocaBytes osVersionInfoSize $ \p -> do
  pokeByteOff p 0 (fromIntegral osVersionInfoSize :: Word32)
  status <- c_RtlGetVersion p
  if status /= 0
    then return ("failed, NTSTATUS 0x" ++ showHex (fromIntegral status :: Word32) "")
    else do
      major <- peekByteOff p 4 :: IO Word32
      minor <- peekByteOff p 8 :: IO Word32
      build <- peekByteOff p 12 :: IO Word32
      return (show major ++ "." ++ show minor ++ "." ++ show build)
  where
    osVersionInfoSize = 276

qpc :: (Ptr Int64 -> IO CInt) -> IO Int64
qpc f = alloca $ \p -> do
  ok <- f p
  if ok == 0 then return 0 else peek p

-- | Four bytes from the system-preferred RNG.
entropy :: IO Word32
entropy = alloca $ \p -> do
  status <- c_BCryptGenRandom nullPtr (castPtr p) 4 bcryptUseSystemPreferredRng
  unless (status == 0) $
    ioError (userError ("BCryptGenRandom failed, NTSTATUS 0x"
                        ++ showHex (fromIntegral status :: Word32) ""))
  peek p
  where
    bcryptUseSystemPreferredRng = 2

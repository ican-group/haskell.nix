{-# LANGUAGE ForeignFunctionInterface #-}
-- | Platform facts on iOS, from libSystem calls that are the same on iOS
-- and macOS (the library is built by the native aarch64-darwin GHC and run
-- on macOS by the CI driver before its objects are retagged for iOS).
module Platform (platformName, facts, entropy) where

import Data.Word (Word8, Word32, Word64)
import Foreign.C.String (CString, withCString, peekCString)
import Foreign.C.Types (CInt(..), CSize(..))
import Foreign.Marshal.Alloc (alloca, allocaBytes)
import Foreign.Ptr (Ptr, nullPtr, castPtr)
import Foreign.Storable (peek, poke, peekByteOff, pokeByteOff)

foreign import ccall unsafe "sysctlbyname"
  c_sysctlbyname :: CString -> Ptr () -> Ptr CSize -> Ptr () -> CSize -> IO CInt

foreign import ccall unsafe "mach_absolute_time"
  c_mach_absolute_time :: IO Word64

-- | Fills a @mach_timebase_info_data_t@ (two @uint32_t@: numer, denom).
foreign import ccall unsafe "mach_timebase_info"
  c_mach_timebase_info :: Ptr Word32 -> IO CInt

foreign import ccall unsafe "arc4random_buf"
  c_arc4random_buf :: Ptr () -> CSize -> IO ()

platformName :: String
platformName = "ios"

-- | A string-valued sysctl, e.g. @hw.machine@ ("iPhone15,2" on a phone,
-- "arm64" on a Mac) or @kern.osproductversion@ ("18.1").
sysctlString :: String -> IO String
sysctlString name = withCString name $ \cname -> alloca $ \lenp -> do
  poke lenp 0
  r <- c_sysctlbyname cname nullPtr lenp nullPtr 0
  len <- peek lenp
  if r /= 0 then return "?" else
    allocaBytes (fromIntegral len + 1) $ \buf -> do
      r' <- c_sysctlbyname cname buf lenp nullPtr 0
      len' <- peek lenp
      pokeByteOff buf (fromIntegral len') (0 :: Word8)
      if r' /= 0 then return "?" else peekCString (castPtr buf)

-- | Time since boot from the Mach absolute clock, in milliseconds.
uptimeMillis :: IO Word64
uptimeMillis = allocaBytes 8 $ \tb -> do
  _ <- c_mach_timebase_info tb
  numer <- peekByteOff tb 0 :: IO Word32
  denom <- peekByteOff tb 4 :: IO Word32
  t <- c_mach_absolute_time
  let ns = (fromIntegral t :: Integer) * fromIntegral numer
           `div` max 1 (fromIntegral denom)
  return (fromIntegral (ns `div` 1000000))

facts :: IO [(String, String)]
facts = do
  machine <- sysctlString "hw.machine"
  osVer   <- sysctlString "kern.osproductversion"
  up      <- uptimeMillis
  return [ ("hw.machine", machine)
         , ("kern.osproductversion", osVer)
         , ("mach_absolute_time (ms)", show up) ]

entropy :: IO Word32
entropy = alloca $ \p -> do
  c_arc4random_buf (castPtr p) 4
  peek p

{-# LANGUAGE ForeignFunctionInterface #-}
-- | macOS: facts from sysctlbyname(3) ("hw.model", "kern.osproductversion"),
-- mach_absolute_time and mach_timebase_info, and getentropy(2) (with
-- arc4random(3) as a fallback) for entropy.  These have fixed C signatures,
-- so they are called directly.
module Platform (platformName, facts, entropy) where

import Data.Bits (shiftL, (.|.))
import Data.Word (Word8, Word32, Word64)
import Foreign.C.String (CString, peekCString, withCString)
import Foreign.C.Types (CChar, CInt (..), CSize (..))
import Foreign.Marshal.Alloc (alloca, allocaBytes)
import Foreign.Marshal.Array (allocaArray, peekArray)
import Foreign.Ptr (Ptr, nullPtr)
import Foreign.Storable (peek, peekElemOff, poke)
import Numeric (showHex)

foreign import ccall unsafe "sysctlbyname"
  c_sysctlbyname :: CString -> Ptr CChar -> Ptr CSize -> Ptr () -> CSize -> IO CInt
foreign import ccall unsafe "mach_absolute_time"
  c_mach_absolute_time :: IO Word64
-- struct mach_timebase_info { uint32_t numer; uint32_t denom; }
foreign import ccall unsafe "mach_timebase_info"
  c_mach_timebase_info :: Ptr Word32 -> IO CInt
foreign import ccall unsafe "getentropy"
  c_getentropy :: Ptr Word8 -> CSize -> IO CInt
foreign import ccall unsafe "arc4random"
  c_arc4random :: IO Word32

platformName :: String
platformName = "darwin"

facts :: IO [(String, String)]
facts = do
  model <- sysctlString "hw.model"
  version <- sysctlString "kern.osproductversion"
  ticks <- c_mach_absolute_time
  tb <- allocaArray 2 $ \p -> do
    r <- c_mach_timebase_info p
    if r /= 0 then return Nothing else do
      n <- peekElemOff p 0
      d <- peekElemOff p 1
      return (Just (n, d))
  rnd <- getEntropy
  return $
    [ ("sysctl hw.model", model)
    , ("sysctl kern.osproductversion", version)
    , ("mach_absolute_time", show ticks)
    ] ++
    (case tb of
       Just (n, d) | d /= 0 ->
         [ ("mach_timebase_info", show n ++ "/" ++ show d)
         , ("uptime (awake)", seconds (fromIntegral ticks * fromIntegral n `div` fromIntegral d)) ]
       _ -> [("mach_timebase_info", "failed")]) ++
    [ ("getentropy", maybe "failed" (\w -> "0x" ++ showHex w "") rnd) ]

entropy :: IO Word32
entropy = getEntropy >>= maybe c_arc4random return

getEntropy :: IO (Maybe Word32)
getEntropy = allocaBytes 4 $ \p -> do
  r <- c_getentropy p 4
  if r /= 0 then return Nothing else do
    bs <- peekArray 4 p
    return (Just (foldr (\b acc -> acc `shiftL` 8 .|. fromIntegral b) 0 bs))

-- | A string-valued sysctl: ask for the size, then fetch it.
sysctlString :: String -> IO String
sysctlString name = withCString name $ \cname -> alloca $ \pLen -> do
  poke pLen 0
  r <- c_sysctlbyname cname nullPtr pLen nullPtr 0
  len <- peek pLen
  if r /= 0 || len == 0 then return "unavailable" else
    allocaBytes (fromIntegral len + 1) $ \buf -> do
      poke pLen len
      r2 <- c_sysctlbyname cname buf pLen nullPtr 0
      if r2 /= 0 then return "unavailable" else peekCString buf

-- | Nanoseconds as seconds with three decimals.
seconds :: Integer -> String
seconds ns =
  let ms = ns `div` 1000000
      frac = show (ms `mod` 1000)
  in show (ms `div` 1000) ++ "." ++ replicate (3 - length frac) '0' ++ frac ++ " s"

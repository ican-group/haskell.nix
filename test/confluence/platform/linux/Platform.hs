{-# LANGUAGE ForeignFunctionInterface #-}
-- | Linux (glibc or musl): facts from uname(2), sysinfo(2), clock_gettime(2)
-- and getrandom(2).  The struct-shaped calls go through small C helpers in
-- cbits/posix/linux.c, because their layouts differ by libc and word size.
module Platform (platformName, facts, entropy) where

import Data.Bits (shiftL, (.|.))
import Data.Int (Int64)
import Data.Word (Word8, Word32, Word64)
import Foreign.C.String (CString, peekCString)
import Foreign.C.Types (CInt (..), CSize (..), CUInt (..))
import Foreign.Marshal.Alloc (alloca, allocaBytes)
import Foreign.Marshal.Array (peekArray)
import Foreign.Ptr (Ptr)
import Foreign.Storable (peek)
import Numeric (showHex)
import System.Posix.Types (CSsize (..))

foreign import ccall unsafe "confluence_uname"
  c_uname :: CInt -> IO CString
foreign import ccall unsafe "confluence_sysinfo"
  c_sysinfo :: Ptr Int64 -> Ptr Word64 -> IO CInt
foreign import ccall unsafe "confluence_monotonic_ns"
  c_monotonic_ns :: IO Word64
foreign import ccall unsafe "getrandom"
  c_getrandom :: Ptr Word8 -> CSize -> CUInt -> IO CSsize

platformName :: String
platformName = "linux"

facts :: IO [(String, String)]
facts = do
  let field i = c_uname i >>= peekCString
  sysname <- field 0
  release <- field 1
  machine <- field 2
  si <- alloca $ \pUp -> alloca $ \pRam -> do
    r <- c_sysinfo pUp pRam
    if r /= 0 then return Nothing
      else (\u t -> Just (u, t)) <$> peek pUp <*> peek pRam
  mono <- c_monotonic_ns
  rnd <- getRandom
  return $
    [ ("uname sysname", sysname)
    , ("uname release", release)
    , ("uname machine", machine)
    ] ++
    (case si of
       Just (up, ram) ->
         [ ("sysinfo uptime", show up ++ " s")
         , ("sysinfo totalram", show (ram `div` (1024 * 1024)) ++ " MiB") ]
       Nothing -> [("sysinfo", "failed")]) ++
    [ ("clock_gettime MONOTONIC", seconds mono)
    , ("getrandom", maybe "failed" (\w -> "0x" ++ showHex w "") rnd)
    ]

-- | Four bytes from getrandom(2); the monotonic clock if that fails.
entropy :: IO Word32
entropy = getRandom >>= maybe (fromIntegral <$> c_monotonic_ns) return

getRandom :: IO (Maybe Word32)
getRandom = allocaBytes 4 $ \p -> do
  n <- c_getrandom p 4 0
  if n /= 4 then return Nothing else do
    bs <- peekArray 4 p
    return (Just (foldr (\b acc -> acc `shiftL` 8 .|. fromIntegral b) 0 bs))

-- | Nanoseconds as seconds with three decimals.
seconds :: Word64 -> String
seconds ns =
  let ms = ns `div` 1000000
      frac = show (ms `mod` 1000)
  in show (ms `div` 1000) ++ "." ++ replicate (3 - length frac) '0' ++ frac ++ " s"

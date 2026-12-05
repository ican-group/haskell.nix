-- | Platform facts for wasm32-wasi, from wasi-libc.  These are plain C calls
-- that bottom out in WASI imports (@clock_time_get@, @random_get@), so the
-- library runs under wasmtime as well as in a browser with a WASI shim.  The
-- JavaScript FFI lives only in the browser frontend (frontend/wasm).
module Platform (platformName, facts, entropy) where

import Data.Int (Int32, Int64)
import Data.Word (Word8, Word32)
import Foreign.C.Types (CInt(..), CLong(..), CSize(..))
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Ptr (Ptr, nullPtr, ptrToWordPtr)
import Foreign.Storable (peekByteOff)
import Numeric (showHex)

platformName :: String
platformName = "wasm"

-- wasi-libc's clockid_t is a pointer: CLOCK_MONOTONIC is @&_CLOCK_MONOTONIC@.
foreign import ccall unsafe "&_CLOCK_MONOTONIC" clockMonotonic :: Ptr ()
foreign import ccall unsafe "&_CLOCK_REALTIME" clockRealtime :: Ptr ()
foreign import ccall unsafe "clock_gettime" c_clock_gettime :: Ptr () -> Ptr () -> IO CInt
foreign import ccall unsafe "getentropy" c_getentropy :: Ptr Word8 -> CSize -> IO CInt
foreign import ccall unsafe "sysconf" c_sysconf :: CInt -> IO CLong
foreign import ccall unsafe "sbrk" c_sbrk :: CLong -> IO (Ptr ())

-- | @clock_gettime@ in nanoseconds.  wasi-libc's @struct timespec@ is an
-- int64 @tv_sec@ followed by a (32-bit) @long tv_nsec@.
clockNs :: Ptr () -> IO (Maybe Integer)
clockNs clk = allocaBytes 16 $ \ts -> do
  r <- c_clock_gettime clk ts
  if r /= 0 then return Nothing else do
    s <- peekByteOff ts 0 :: IO Int64
    ns <- peekByteOff ts 8 :: IO Int32
    return (Just (toInteger s * 1000000000 + toInteger ns))

facts :: IO [(String, String)]
facts = do
  mono <- clockNs clockMonotonic
  real <- clockNs clockRealtime
  e <- entropy
  page <- c_sysconf 30 -- _SC_PAGESIZE
  brk <- c_sbrk 0
  return
    [ ("clock_gettime(CLOCK_MONOTONIC)", maybe "failed" (\n -> show n ++ " ns") mono)
    , ("clock_gettime(CLOCK_REALTIME)", maybe "failed" (\n -> show (n `div` 1000000000) ++ " s since 1970") real)
    , ("getentropy", "0x" ++ showHex e "")
    , ("sysconf(_SC_PAGESIZE)", show page)
    , ("sbrk(0)", if brk == nullPtr then "null" else "0x" ++ showHex (toInteger (ptrToWordPtr brk)) "")
    ]

-- | Four bytes from @getentropy@ (WASI @random_get@).
entropy :: IO Word32
entropy = allocaBytes 4 $ \p -> do
  r <- c_getentropy p 4
  if r /= 0 then return 1 else peekByteOff p 0

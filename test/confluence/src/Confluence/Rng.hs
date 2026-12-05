-- | A small deterministic RNG.  Explicit 'Word32' arithmetic keeps levels
-- identical on 32-bit (wasm32, armv7a, i686) and 64-bit targets.
module Confluence.Rng (Rng, mkRng, nextWord, below) where

import Data.Bits (shiftL, shiftR, xor)
import Data.Word (Word32)

newtype Rng = Rng Word32

mkRng :: Word32 -> Rng
mkRng s = Rng (if s == 0 then 0x9e3779b9 else s)

-- | xorshift32.
nextWord :: Rng -> (Word32, Rng)
nextWord (Rng x0) = (x3, Rng x3)
  where
    x1 = x0 `xor` (x0 `shiftL` 13)
    x2 = x1 `xor` (x1 `shiftR` 17)
    x3 = x2 `xor` (x2 `shiftL` 5)

-- | A value in @[0, n)@.
below :: Int -> Rng -> (Int, Rng)
below n g = let (w, g') = nextWord g in (fromIntegral (w `mod` fromIntegral n), g')

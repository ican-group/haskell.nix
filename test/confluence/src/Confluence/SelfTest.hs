-- | Replays the built-in solutions.  Every line must be identical on every
-- target: it is compared with expected-selftest.txt.
--
-- For each of levels 1-3:
--
-- > level <n> start <hex>        -- checksum of the fresh level's RGBA frame
-- > level <n> tap <x> <y> <hex>  -- after each solution tap (after the final
-- >                              -- Release tap: once the animation is over)
-- > level <n> won <Bool> <hex>
module Confluence.SelfTest (selfTest) where

import Data.Word (Word8)
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Ptr (Ptr)
import Numeric (showHex)
import Confluence.Game
import Confluence.Raster

selfTest :: IO [String]
selfTest = allocaBytes frameBytes $ \p -> concat <$> mapM (one p) [1, 2, 3]

one :: Ptr Word8 -> Int -> IO [String]
one p n = do
  let g0 = newGame n
  c0 <- frame g0
  (g, ls) <- steps g0 (solution g0)
  c <- frame g
  return $ (pre ++ "start " ++ hex c0)
         : ls ++ [pre ++ "won " ++ show (won g) ++ " " ++ hex c]
  where
    pre = "level " ++ show n ++ " "
    hex c = showHex c ""
    frame g = renderInto RGBA p g >> checksum p frameBytes
    steps g [] = return (g, [])
    steps g ((x, y) : rest) = do
      let g' = settle (tap x y g)
      c <- frame g'
      (g'', ls) <- steps g' rest
      return (g'', (pre ++ "tap " ++ show x ++ " " ++ show y ++ " " ++ hex c) : ls)
    settle g | animating g = settle (tick g)
             | otherwise = g

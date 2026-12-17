module UnitIdsDep (describe) where

-- Not exported, so its symbol is local to this module's object unless an
-- unfolding that mentions it is in the interface file.
secret :: Int -> Int
secret n = if n > 1000 then n `div` 3 else secret (n * n + 7)
{-# NOINLINE secret #-}

-- Recursive and overloaded: never inlined, and its unfolding is too big to be
-- in the interface file by default.  With `-fexpose-all-unfoldings` it is, and
-- a module compiled with `-fspecialise-aggressively` that uses `describe` at a
-- known type makes its own specialisation, which refers to `secret`.
describe :: (Show a, Num a, Ord a) => Int -> a -> [String]
describe n x
  | n <= 0 = ["done " ++ show x]
  | x > 100 = ("big " ++ show (secret n) ++ " " ++ show x) : describe (n - 1) (x - 100)
  | x < 0 = ("negative " ++ show (secret (n + 1)) ++ " " ++ show x) : describe (n - 1) (negate x)
  | otherwise = ("small " ++ show (secret (n + 2)) ++ " " ++ show x) : describe (n - 1) (x * x + 1)

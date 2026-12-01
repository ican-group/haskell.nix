module Main (main) where

import Constants

main :: IO ()
main
  | int32Size == 4 && answer == 42 = putStrLn "hsc2hs constants ok"
  | otherwise = error ("unexpected constants: " ++ show (int32Size, answer))

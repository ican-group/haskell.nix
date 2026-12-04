module Main where

import qualified Greeter.World
import qualified Greeter.Backpack

main :: IO ()
main = do
  putStrLn Greeter.World.greeting
  putStrLn Greeter.Backpack.greeting

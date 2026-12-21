module Main (main) where

import Control.Monad.State (execState, modify)
import qualified Data.Map.Strict as Map

-- Count the words of a sentence with a Map in a State monad.
main :: IO ()
main = do
  let ws = words "the quick brown fox jumps over the lazy dog the end"
      counts = execState (mapM_ (\w -> modify (Map.insertWith (+) w (1 :: Int))) ws) Map.empty
  print (Map.toList counts)

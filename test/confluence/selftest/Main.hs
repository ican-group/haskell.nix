module Main (main) where

import System.IO
import Confluence.SelfTest (selfTest)
import qualified Platform

main :: IO ()
main = do
  -- Platform facts vary by machine, so they go to stderr; stdout is the
  -- golden output.
  hPutStrLn stderr ("platform: " ++ Platform.platformName)
  Platform.facts >>= mapM_ (\(k, v) -> hPutStrLn stderr ("  " ++ k ++ ": " ++ v))
  selfTest >>= mapM_ putStrLn

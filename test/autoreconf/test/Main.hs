module Main (main) where

import AutoreconfTest (configured)
import System.Exit (exitFailure)

main :: IO ()
main
  | configured = putStrLn "configure ran"
  | otherwise = putStrLn "configure did not run" >> exitFailure

module Main (main) where

import Greet (greet)
import System.Exit (exitFailure)

main :: IO ()
main =
  if greet "AIHC" == "Hello, AIHC!"
    then putStrLn "greet-test passed"
    else exitFailure

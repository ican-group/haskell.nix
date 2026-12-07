{-# LANGUAGE TemplateHaskell #-}
module Main (main) where

import Language.Haskell.TH (stringE)

main :: IO ()
main = putStrLn $(stringE "Hello from devx")

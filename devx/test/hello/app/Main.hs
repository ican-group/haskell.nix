{-# LANGUAGE CPP #-}
{-# LANGUAGE TemplateHaskell #-}
module Main (main) where

-- The JavaScript backend only runs Template Haskell from GHC 9.10.
#if defined(javascript_HOST_ARCH) && __GLASGOW_HASKELL__ < 910
main :: IO ()
main = putStrLn "Hello from devx"
#else
import Language.Haskell.TH (stringE)

main :: IO ()
main = putStrLn $(stringE "Hello from devx")
#endif

module Main (main) where
import Fields (fields)

main :: IO ()
main = print (fields "mhs,cabal,nix")

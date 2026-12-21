module Main (main) where
import MicroHsTest (fields)

main :: IO ()
main = print (fields "mhs,mcabal,nix")

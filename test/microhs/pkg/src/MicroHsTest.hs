module MicroHsTest (fields) where
import Data.List.Split (splitOn)

fields :: String -> [String]
fields = splitOn ","

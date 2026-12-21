-- A `map` of our own, for UseMine and TopB to import.
module Mine(map) where
import Prelude ()

map :: (a -> b) -> [a] -> [b]
map _ [] = []
map f (x:xs) = f x : map f xs

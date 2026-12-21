-- Compiled with -XNoImplicitPrelude on the mhs command line (augustss/MicroHs#609).
-- `map` and `length` here would clash with the Prelude's if it were imported.
module NoPrelude(main) where
import System.IO (IO, putStrLn)
import Data.List (sort)

map :: (a -> b) -> [a] -> [b]
map _ [] = []
map f (x:xs) = f x : map f xs

length :: [a] -> [()]
length = map (\_ -> ())

main :: IO ()
main = case (length "abc", sort "cba") of
  ([(), (), ()], "abc") -> putStrLn "NoImplicitPrelude OK"
  _                     -> putStrLn "wrong"

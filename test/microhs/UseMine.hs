-- Compiles only with -XNoImplicitPrelude (augustss/MicroHs#609): with the
-- implicit Prelude, `map` is ambiguous between Prelude's and Mine's.
module UseMine(main) where
import System.IO (IO, putStrLn)
import Mine (map)

main :: IO ()
main = putStrLn (map (\c -> c) "UseMine OK")

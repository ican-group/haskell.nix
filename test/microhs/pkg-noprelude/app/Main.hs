module Main(main) where
import Prelude (IO, putStrLn)
import NP.A (str, hidden)
import NPExe.Helper (helper)

main :: IO ()
main = putStrLn (helper str hidden)

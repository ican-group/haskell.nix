-- Loads each shared library it is given, as GHC does with a project's
-- dependencies when it runs a Template Haskell splice.  `RTLD_NOW` makes an
-- undefined symbol an error here rather than when it is first used.
module Main (main) where

import System.Environment (getArgs)
import System.Posix.DynamicLinker (RTLDFlags (RTLD_GLOBAL, RTLD_NOW), dlopen)
import UnitIdsDep (describe)

main :: IO ()
main = do
  mapM_ putStrLn (describe 2 (5 :: Int))
  getArgs >>= mapM_ (\lib -> dlopen lib [RTLD_NOW, RTLD_GLOBAL] >> putStrLn ("loaded " ++ lib))

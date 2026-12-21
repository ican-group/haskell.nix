-- Must NOT compile with -XNoImplicitPrelude: `print` comes from the Prelude.
module NoPreludeUndefined(main) where
import System.IO (IO)

main :: IO ()
main = print ()

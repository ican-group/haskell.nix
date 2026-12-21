-- With `mhs -XNoImplicitPrelude TopA TopB` TopB is first reached as TopA's
-- import; it is on the command line, so it must still lose the Prelude.
module TopA(str) where
import TopB (str)

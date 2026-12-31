module NPExe.Helper(helper) where
import Prelude ((++))
import NP.List (map)

helper a b = map (\c -> c) (a ++ " " ++ b)

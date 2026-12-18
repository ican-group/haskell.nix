module UnitIdsConsumer (consume) where

import UnitIdsDep (describe)

consume :: Int -> [String]
consume n = describe n (3 :: Integer)

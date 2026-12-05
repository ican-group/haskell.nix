{-# LANGUAGE BangPatterns #-}
-- | Pure game logic for Confluence.
--
-- The board is a 9x9 grid with stones (which block waves) and seeds.  The
-- player places up to N drops; each drop has a delay (0-3).  On Release every
-- drop emits a wave front that starts at its delay and advances one cell per
-- tick along shortest 4-neighbour paths around the stones.  A seed blooms when
-- two or more fronts reach it on the same tick; bloom every seed to win.
--
-- Levels are generated from the level number with 'Confluence.Rng': stones
-- and a hidden set of drops are placed, the waves are simulated, and the
-- seeds are picked from the cells where the hidden fronts met.  So every
-- level is solvable by construction, and the hidden drops are 'solution'.
--
-- Everything here is plain 'Int' arithmetic on small values plus a 'Word32'
-- RNG, so it is identical on 32-bit and 64-bit targets.
module Confluence.Game
  ( Game
  , Cell
  , boardW, boardH
  , newGame
  , level
  , tap
  , tick
  , animating
  , won
  , solution
    -- * Layout (pixel geometry on the 360x520 logical screen)
  , cellPx, boardX, boardY
  , Box, resetButton, releaseButton, inBox, boxCentre
  , cellCentre, cellAt
    -- * Views used by the renderers
  , Phase(..)
  , phase
  , stoneCells
  , seedCells
  , dropList
  , maxDrops
  , dropsLeft
  , canRelease
  , fronts
  , meetsNow
  , fizzles
  , statusText
  ) where

import Data.Bits (xor)
import Data.List (nub, sort)
import Data.Word (Word32)
import Confluence.Rng

-- | (column, row), both 0-based.
type Cell = (Int, Int)

boardW, boardH :: Int
boardW = 9
boardH = 9

------------------------------------------------------------------------------
-- Layout

-- | A pixel rectangle: x, y, width, height.
type Box = (Int, Int, Int, Int)

cellPx, boardX, boardY :: Int
cellPx = 40
boardX = 0
boardY = 60

resetButton, releaseButton :: Box
resetButton   = (14, 436, 128, 56)
releaseButton = (156, 436, 190, 56)

inBox :: Box -> Int -> Int -> Bool
inBox (bx, by, bw, bh) x y = x >= bx && x < bx + bw && y >= by && y < by + bh

boxCentre :: Box -> (Int, Int)
boxCentre (bx, by, bw, bh) = (bx + bw `div` 2, by + bh `div` 2)

cellCentre :: Cell -> (Int, Int)
cellCentre (c, r) = (boardX + c * cellPx + cellPx `div` 2, boardY + r * cellPx + cellPx `div` 2)

cellAt :: Int -> Int -> Maybe Cell
cellAt x y
  | x < boardX || y < boardY = Nothing
  | c >= boardW || r >= boardH = Nothing
  | otherwise = Just (c, r)
  where
    c = (x - boardX) `div` cellPx
    r = (y - boardY) `div` cellPx

------------------------------------------------------------------------------
-- State

-- | The result of simulating one set of drops.
data Sim = Sim
  { simArrive :: [[Int]]        -- ^ per drop, per cell index: arrival tick (-1 = never)
  , simEnd    :: !Int           -- ^ last tick worth showing
  , simMeet   :: [(Cell, Int)]  -- ^ cells where >= 2 fronts met, with the first such tick
  }

data Phase
  = Editing                     -- ^ placing drops
  | Running !Int                -- ^ the release animation, at this tick
  | Shown                       -- ^ the animation is over; results are shown
  deriving (Eq, Show)

data Game = Game
  { level     :: !Int
  , stones    :: [Cell]
  , seeds     :: [Cell]
  , maxDrops  :: !Int
  , hidden    :: [(Cell, Int)]  -- ^ the generator's drops (the solution)
  , drops     :: [(Cell, Int)]  -- ^ the player's drops and delays, in placement order
  , phase     :: !Phase
  , lastSim   :: Maybe Sim      -- ^ the most recent release (kept while editing)
  }

------------------------------------------------------------------------------
-- Waves

allCells :: [Cell]
allCells = [ (c, r) | r <- [0 .. boardH - 1], c <- [0 .. boardW - 1] ]

neighbours :: Cell -> [Cell]
neighbours (c, r) =
  [ (c', r') | (c', r') <- [(c, r - 1), (c + 1, r), (c, r + 1), (c - 1, r)]
             , c' >= 0, r' >= 0, c' < boardW, r' < boardH ]

-- | Shortest 4-neighbour path lengths from a cell, around the stones, in
-- 'allCells' order (-1 where unreachable).
distances :: [Cell] -> Cell -> [Int]
distances st src = [ maybe (-1) id (lookup c found) | c <- allCells ]
  where
    found = go [src] [src] 0
    go [] _ _ = []
    go front seen !d = [ (c, d) | c <- front ] ++ go next (next ++ seen) (d + 1)
      where next = nub [ n | c <- front, n <- neighbours c
                           , n `notElem` seen, n `notElem` st ]

simulate :: [Cell] -> [(Cell, Int)] -> Sim
simulate st ds = Sim arr end meets
  where
    arr = [ map (\d -> if d < 0 then -1 else d + dl) (distances st c) | (c, dl) <- ds ]
    end = 1 + maximum (0 : concat arr)
    meets = [ (c, t) | (c, ts) <- zip allCells (cols arr)
                     , Just t <- [firstDup (sort (filter (>= 0) ts))] ]
    cols xss = case traverse uncons' xss of
      Just hts | not (null xss) -> map fst hts : cols (map snd hts)
      _ -> []
    uncons' (x : xs) = Just (x, xs)
    uncons' [] = Nothing
    firstDup (a : b : rest) | a == b = Just a
                            | otherwise = firstDup (b : rest)
    firstDup _ = Nothing

------------------------------------------------------------------------------
-- Level generation

-- | How a level's difficulty grows with its number.
data Params = Params { pDrops, pStones, pSeeds, pMaxDelay :: !Int }

params :: Int -> Params
params n = Params
  { pDrops    = if n >= 3 then 3 else 2
  , pStones   = min 18 (4 + 2 * n)
  , pSeeds    = min 4 (1 + (n + 1) `div` 2)
  , pMaxDelay = min 3 n
  }

-- | The level number is also the RNG seed.
newGame :: Int -> Game
newGame n0 = generate (warm (8 :: Int) (mkRng seed0))
  where
    n = max 1 n0
    p = params n
    seed0 = (fromIntegral n * 0x9E3779B1) `xor` (0x5BD1E995 :: Word32)
    warm 0 g = g
    warm k g = warm (k - 1) (snd (nextWord g))

    generate g0 =
      let (st, g1)   = pickDistinct (pStones p) allCells g0
          (dcs, g2)  = pickSpread (pDrops p) (filter (`notElem` st) allCells) g1
          (dls, g3)  = delays (length dcs) g2
          hid        = zip dcs dls
          sim        = simulate st hid
          cands      = [ c | (c, _) <- simMeet sim, c `notElem` dcs ]
          (sds, g4)  = chooseSeeds (pSeeds p) cands g3
      in if length cands < 2 || length dcs < pDrops p
           then generate g4
           else Game { level = n, stones = sort st, seeds = sort sds
                     , maxDrops = pDrops p, hidden = hid, drops = []
                     , phase = Editing, lastSim = Nothing }

    delays :: Int -> Rng -> ([Int], Rng)
    delays 0 g = ([], g)
    delays k g = let (d, g') = below (pMaxDelay p + 1) g
                     (ds, g'') = delays (k - 1) g'
                 in (d : ds, g'')

-- | @k@ distinct random elements of a list.
pickDistinct :: Int -> [a] -> Rng -> ([a], Rng)
pickDistinct k0 xs0 = go k0 xs0 []
  where
    go 0 _ acc g = (reverse acc, g)
    go _ [] acc g = (reverse acc, g)
    go k xs acc g =
      let (i, g') = below (length xs) g
      in case splitAt i xs of
           (before, x : after) -> go (k - 1 :: Int) (before ++ after) (x : acc) g'
           _ -> (reverse acc, g')

manhattan :: Cell -> Cell -> Int
manhattan (a, b) (c, d) = abs (a - c) + abs (b - d)

-- | @k@ random cells at least 3 apart (fewer if the board does not allow it).
pickSpread :: Int -> [Cell] -> Rng -> ([Cell], Rng)
pickSpread k0 pool0 = go k0 pool0 []
  where
    go 0 _ acc g = (reverse acc, g)
    go _ [] acc g = (reverse acc, g)
    go k pool acc g =
      let (i, g') = below (length pool) g
          c = pool !! i
      in go (k - 1 :: Int) (filter (\o -> manhattan o c >= 3) pool) (c : acc) g'

-- | The first seed is random; each further one is the candidate furthest
-- (by Manhattan distance) from the seeds chosen so far (earliest on ties).
chooseSeeds :: Int -> [Cell] -> Rng -> ([Cell], Rng)
chooseSeeds _ [] g = ([], g)
chooseSeeds k cands g =
  let (i, g') = below (length cands) g
  in (go (k - 1) [cands !! i], g')
  where
    go :: Int -> [Cell] -> [Cell]
    go 0 acc = reverse acc
    go j acc =
      case [ (negate (minimum (map (manhattan c) acc)), c) | c <- cands, c `notElem` acc ] of
        [] -> reverse acc
        scored -> go (j - 1) (snd (minimum scored) : acc)

------------------------------------------------------------------------------
-- Input

-- | A tap at pixel coordinates in the 360x520 logical screen.
tap :: Int -> Int -> Game -> Game
tap x y g
  | won g = newGame (level g + 1)
  | animating g = g
  | inBox resetButton x y = g { drops = [], phase = Editing, lastSim = Nothing }
  | inBox releaseButton x y = if canRelease g then release g else g
  | Just c <- cellAt x y = place c g
  | otherwise = g

place :: Cell -> Game -> Game
place c g
  | c `elem` stones g || c `elem` seeds g = g
  | Just d <- lookup c (drops g) =
      if d >= 3 then edited (filter ((/= c) . fst) (drops g))
                else edited [ if c' == c then (c', d + 1) else e | e@(c', _) <- drops g ]
  | length (drops g) < maxDrops g = edited (drops g ++ [(c, 0)])
  | otherwise = g
  where
    -- The last release's blooms and fizzles stay visible while editing.
    edited ds = g { drops = ds, phase = Editing }

release :: Game -> Game
release g = g { phase = Running 0, lastSim = Just (simulate (stones g) (drops g)) }

-- | Advance the release animation by one step.
tick :: Game -> Game
tick g = case (phase g, lastSim g) of
  (Running t, Just s) | t >= simEnd s -> g { phase = Shown }
                      | otherwise     -> g { phase = Running (t + 1) }
  (Running _, Nothing) -> g { phase = Shown }
  _ -> g

animating :: Game -> Bool
animating g = case phase g of
  Running _ -> True
  _ -> False

won :: Game -> Bool
won g = phase g == Shown && not (null (seeds g)) && all snd (seedCells g)

-- | Pixel taps that solve the level from a fresh 'newGame' (including the
-- final tap on Release).
solution :: Game -> [(Int, Int)]
solution g = concat [ replicate (d + 1) (cellCentre c) | (c, d) <- hidden g ]
             ++ [boxCentre releaseButton]

------------------------------------------------------------------------------
-- Views

stoneCells :: Game -> [Cell]
stoneCells = stones

-- | Seeds, and whether each has bloomed (so far in the current release, or
-- in the last one).
seedCells :: Game -> [(Cell, Bool)]
seedCells g = [ (c, bloomed c) | c <- seeds g ]
  where
    upTo = case phase g of
      Running t -> t
      _ -> maxBound
    bloomed c = case lastSim g of
      Just s | Just t <- lookup c (simMeet s) -> t <= upTo
      _ -> False

dropList :: Game -> [(Cell, Int)]
dropList = drops

dropsLeft :: Game -> Int
dropsLeft g = maxDrops g - length (drops g)

canRelease :: Game -> Bool
canRelease g = not (null (drops g)) && not (animating g) && not (won g)

-- | The wave fronts to draw now: (drop index, cell, age) where age 0 is the
-- current front and age 1 the one a tick ago.
fronts :: Game -> [(Int, Cell, Int)]
fronts g = case (phase g, lastSim g) of
  (Running t, Just s) ->
    [ (i, c, age) | (i, arr) <- zip [0 ..] (simArrive s), age <- [1, 0]
                  , (c, a) <- zip allCells arr, a >= 0, a == t - age ]
  _ -> []

-- | Cells where two or more fronts are meeting on this very tick.
meetsNow :: Game -> [Cell]
meetsNow g = case (phase g, lastSim g) of
  (Running t, Just s) -> [ c | (c, t') <- simMeet s, t' == t ]
  _ -> []

-- | After a release: cells where fronts met that are not seeds (or drops).
fizzles :: Game -> [Cell]
fizzles g = case (phase g, lastSim g) of
  (Running _, _) -> []
  (_, Just s) -> [ c | (c, _) <- simMeet s, c `notElem` seeds g
                     , c `notElem` map fst (drops g) ]
  _ -> []

-- | One line of help for the HUD (at most 24 characters).
statusText :: Game -> String
statusText g
  | won g = "BLOOMED! TAP FOR NEXT"
  | animating g = "WAVES FLOWING..."
  | phase g == Shown = show nb ++ "/" ++ show (length (seeds g)) ++ " BLOOMED. TRY AGAIN"
  | null (drops g) = "TAP CELLS TO PLACE DROPS"
  | dropsLeft g > 0 = "TAP DROP AGAIN TO DELAY"
  | otherwise = "READY? TAP RELEASE"
  where
    nb = length (filter snd (seedCells g))

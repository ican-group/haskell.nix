-- | The game as logical shapes on a fixed 360x520 screen.
--
-- Layout: a HUD (level, drops left, status) in y 0..59, the 9x9 board of
-- 40px cells in y 60..419, and the RESET / RELEASE buttons below.  The
-- geometry (and so the hit-testing) lives in "Confluence.Game".
module Confluence.Scene
  ( Color(..), Shape(..), screenW, screenH, scene
  , textWidth, dropColor
  ) where

import Data.Word (Word8)
import Confluence.Game

data Color = Color !Word8 !Word8 !Word8
  deriving (Eq, Show)

data Shape
  = Rect   !Int !Int !Int !Int !Color   -- ^ x y w h
  | Disc   !Int !Int !Int !Color        -- ^ centre x, centre y, radius
  | Ring   !Int !Int !Int !Int !Color   -- ^ centre x, centre y, radius, thickness
  | Label  !Int !Int !Int !Color String -- ^ x y scale (5x7 glyphs, 6*scale advance)
  deriving (Eq, Show)

screenW, screenH :: Int
screenW = 360
screenH = 520

-- | Pixel width of a 'Label' string at a scale.
textWidth :: Int -> String -> Int
textWidth s str = max 0 (6 * s * length str - s)

------------------------------------------------------------------------------
-- Palette

bg, panel, cellA, cellB, stoneC, stoneHi, textC, dimText, seedC, petal,
  bloomCore, fizzleC, meetC, buttonOff, resetC, releaseC, winC :: Color
bg        = Color 15 19 33
panel     = Color 24 30 52
cellA     = Color 33 41 70
cellB     = Color 38 47 79
stoneC    = Color 82 88 108
stoneHi   = Color 112 119 140
textC     = Color 236 239 244
dimText   = Color 140 156 190
seedC     = Color 102 214 140
petal     = Color 255 120 170
bloomCore = Color 255 214 92
fizzleC   = Color 236 112 82
meetC     = Color 255 255 255
buttonOff = Color 52 60 86
resetC    = Color 196 78 92
releaseC  = Color 46 160 120
winC      = Color 255 214 92

-- | The colour of the i-th drop (and its waves).
dropColor :: Int -> Color
dropColor i = case i `mod` 3 of
  0 -> Color 84 182 255
  1 -> Color 194 128 255
  _ -> Color 255 176 64

-- | Halfway towards the background.
dim :: Color -> Color
dim (Color r g b) = Color (mid r 33) (mid g 41) (mid b 70)
  where
    mid :: Word8 -> Word8 -> Word8
    mid x y = fromIntegral ((fromIntegral x + fromIntegral y :: Int) `div` 2)

------------------------------------------------------------------------------

scene :: Game -> [Shape]
scene g = concat
  [ [Rect 0 0 screenW screenH bg]
  , hud g
  , board g
  , buttons g
  ]

roundRect :: Int -> Int -> Int -> Int -> Int -> Color -> [Shape]
roundRect x y w h r c =
  [ Rect (x + r) y (w - 2 * r) h c
  , Rect x (y + r) w (h - 2 * r) c
  , Disc (x + r) (y + r) r c
  , Disc (x + w - 1 - r) (y + r) r c
  , Disc (x + r) (y + h - 1 - r) r c
  , Disc (x + w - 1 - r) (y + h - 1 - r) r c
  ]

-- | A label centred on a point.
centred :: Int -> Int -> Int -> Color -> String -> Shape
centred cx cy s c str = Label (cx - textWidth s str `div` 2) (cy - 7 * s `div` 2) s c str

hud :: Game -> [Shape]
hud g =
  [ Label 14 10 3 textC ("LEVEL " ++ show (level g))
  , Label (slotsX - 10 - textWidth 2 "DROPS") 14 2 dimText "DROPS"
  , Label 14 38 2 (if won g then winC else dimText) (statusText g)
  ] ++ concat
  [ if i < used then [Ring cx 21 9 2 buttonOff]
                else [Disc cx 21 9 (dropColor i)]
  | i <- [0 .. maxDrops g - 1], let cx = slotsX + 9 + 24 * i ]
  where
    used = maxDrops g - dropsLeft g
    slotsX = 346 - 24 * maxDrops g + 6

board :: Game -> [Shape]
board g = concat
  [ [Rect (boardX - 0) (boardY - 1) (boardW * cellPx) (boardH * cellPx + 2) panel]
  , [ Rect (x + 1) (y + 1) (cellPx - 2) (cellPx - 2) (if even (c + r) then cellA else cellB)
    | r <- [0 .. boardH - 1], c <- [0 .. boardW - 1], let (x, y) = corner (c, r) ]
  , concat [ stone (corner c) | c <- stoneCells g ]
  , concat [ fizzle (cellCentre c) | c <- fizzles g ]
  , concat [ seed (cellCentre c) b | (c, b) <- seedCells g ]
  , concat [ front i (cellCentre c) age | (i, c, age) <- fronts g ]
  , [ Ring x y 18 3 meetC | c <- meetsNow g, let (x, y) = cellCentre c ]
  , concat [ drop' i (cellCentre c) d | (i, (c, d)) <- zip [0 ..] (dropList g) ]
  ]
  where
    corner (c, r) = (boardX + c * cellPx, boardY + r * cellPx)
    stone (x, y) = roundRect (x + 4) (y + 4) 32 32 6 stoneC
                   ++ roundRect (x + 8) (y + 7) 18 8 3 stoneHi
    fizzle (x, y) = [Disc x y 4 fizzleC, Ring x y 11 2 (dim fizzleC)]
    seed (x, y) False = [Ring x y 10 3 seedC, Disc x y 4 seedC]
    seed (x, y) True =
      [ Disc (x + dx) (y + dy) 8 petal | (dx, dy) <- [(-8, 0), (8, 0), (0, -8), (0, 8)] ]
      ++ [Disc x y 7 bloomCore]
    front i (x, y) 0 = [Ring x y 17 3 (dropColor i)]
    front i (x, y) _ = [Ring x y 11 2 (dim (dropColor i))]
    drop' i (x, y) d =
      [ Disc x y 14 (dropColor i)
      , Ring x y 14 2 textC
      , centred (x + 1) (y + 1) 2 bg (show d)
      ]

buttons :: Game -> [Shape]
buttons g = button resetButton (if null (dropList g) || won g then buttonOff else resetC) "RESET"
         ++ button releaseButton (if canRelease g then releaseC else buttonOff) "RELEASE"
  where
    button b@(x, y, w, h) c str =
      roundRect x y w h 12 c ++ [uncurry (\cx cy -> centred cx (cy + 1) 3 textC str) (boxCentre b)]

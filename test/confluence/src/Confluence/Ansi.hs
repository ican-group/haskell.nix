-- | The scene as ANSI terminal text, and terminal clicks back to taps.
--
-- Layout (1-based rows; 'ansiCols' wide):
--
-- >  1  LEVEL n                 DROPS @@.
-- >  2  status text
-- >  4-12  the board, 2 columns per cell (columns 5..22)
-- > 14  [  RESET  ]  [  RELEASE  ]
--
-- Only ASCII is printed, so it works whatever the terminal's locale.
module Confluence.Ansi (ansiCols, ansiRows, renderAnsi, ansiToTap) where

import Confluence.Game

-- | The terminal area the UI needs.
ansiCols, ansiRows :: Int
ansiCols = 2 * boardW + 8
ansiRows = boardH + 6

boardCol0, boardRow0, buttonRow :: Int
boardCol0 = 5
boardRow0 = 4
buttonRow = boardRow0 + boardH + 1

-- | Button spans on 'buttonRow': first and last column, label.
resetSpan, releaseSpan :: (Int, Int, String)
resetSpan   = (3, 11, "  RESET  ")
releaseSpan = (14, 24, "  RELEASE  ")

-- | A run of text with 256-colour foreground and background.
data Run = Run !Int !Int String

bgC :: Int
bgC = 234

dropFg :: Int -> Int
dropFg i = [39, 141, 214] !! (i `mod` 3)

-- | A full redraw (cursor-home first, no clear, so it does not flicker).
renderAnsi :: Game -> String
renderAnsi g = "\ESC[H" ++ concat (zipWith line [1 ..] (rows g)) ++ "\ESC[0m"
  where
    line r runs = "\ESC[" ++ show (r :: Int) ++ ";1H" ++ concatMap run (pad runs) ++ "\ESC[0m"
    run (Run fg bgc s) = "\ESC[38;5;" ++ show fg ++ ";48;5;" ++ show bgc ++ "m" ++ s
    pad runs = let n = sum [ length s | Run _ _ s <- runs ]
               in runs ++ [Run 250 bgC (replicate (ansiCols - n) ' ') | n < ansiCols]

rows :: Game -> [[Run]]
rows g =
  [ [Run 255 bgC (" LEVEL " ++ lv), Run 245 bgC (replicate gap ' ' ++ "DROPS ")]
      ++ [ if i < used then Run 240 bgC "." else Run (dropFg i) bgC "@" | i <- [0 .. maxDrops g - 1] ]
  , [Run (if won g then 220 else 110) bgC (" " ++ statusText g)]
  , []
  ] ++ [ Run 250 bgC "    " : [ cell (c, r) | c <- [0 .. boardW - 1] ] | r <- [0 .. boardH - 1] ]
    ++ [ []
       , [ Run 250 bgC "  ", button resetSpan (if null (dropList g) || won g then 238 else 131)
         , Run 250 bgC "  ", button releaseSpan (if canRelease g then 29 else 238) ]
       , [] ]
  where
    lv = show (level g)
    used = maxDrops g - dropsLeft g
    gap = ansiCols - 7 - length lv - 6 - maxDrops g - 1
    button (_, _, s) b = Run 255 b s

    ds = dropList g
    fr = fronts g
    meet = meetsNow g
    fz = fizzles g
    sd = seedCells g
    cell c
      | c `elem` stoneCells g = Run 247 241 "##"
      | Just (i, d) <- lookup c (zip (map fst ds) (zip [0 :: Int ..] (map snd ds))) =
          Run 16 (dropFg i) (" " ++ show d)
      | c `elem` meet = Run 16 231 "<>"
      | Just b <- lookup c sd =
          if b then Run 226 205 "**" else Run 77 base "()"
      | (i, _, _) : _ <- [ f | f@(_, c', 0) <- fr, c' == c ] = Run 16 (dropFg i) "  "
      | (i, _, _) : _ <- [ f | f@(_, c', 1) <- fr, c' == c ] = Run (dropFg i) base "::"
      | c `elem` fz = Run 209 base "xx"
      | otherwise = Run 250 base "  "
      where
        base = if even (fst c + snd c) then 236 else 237

-- | Map a 1-based terminal column and row to the pixel tap it stands for.
-- Clicks elsewhere in the UI map to a harmless HUD tap (which still moves
-- on to the next level after a win).
ansiToTap :: Int -> Int -> Maybe (Int, Int)
ansiToTap col row
  | col < 1 || row < 1 || col > ansiCols || row > ansiRows = Nothing
  | row >= boardRow0 && row < boardRow0 + boardH
  , col >= boardCol0 && col < boardCol0 + 2 * boardW
  = Just (cellCentre ((col - boardCol0) `div` 2, row - boardRow0))
  | row == buttonRow, within resetSpan = Just (boxCentre resetButton)
  | row == buttonRow, within releaseSpan = Just (boxCentre releaseButton)
  | otherwise = Just (180, 30)
  where
    within (a, b, _) = col >= a && col <= b

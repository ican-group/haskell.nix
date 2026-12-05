-- | The terminal frontend for Linux, macOS and Android: the board drawn with
-- ANSI colours, played with the mouse (xterm SGR reporting).
--
-- > confluence              -- a random level (from Platform.entropy)
-- > confluence --level N    -- start at level N
-- > confluence --facts      -- print the platform facts and exit
module Main (main) where

import Control.Concurrent (yield)
import Control.Exception (catch, throwIO)
import Control.Monad (unless, when)
import Data.Bits ((.&.))
import Data.Char (isDigit)
import Data.Word (Word64)
import GHC.Clock (getMonotonicTimeNSec)
import System.Environment (getArgs, getProgName)
import System.Exit (exitFailure)
import System.IO
import System.IO.Error (isEOFError)
import Text.Read (readMaybe)

import Confluence.Ansi (ansiCols, ansiRows, ansiToTap, renderAnsi)
import Confluence.App
import Confluence.Game (Game, animating)
import qualified Platform
import Posix.Terminal

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--facts"] -> printFacts
    ["--level", n] | Just l <- readMaybe n, l >= 1 -> play l
    [] -> Platform.entropy >>= \e -> play (1 + fromIntegral (e `mod` 50))
    _ -> usage

usage :: IO ()
usage = do
  name <- getProgName
  hPutStrLn stderr $ unlines
    [ "usage: " ++ name ++ " [--level N | --facts]"
    , "  Click cells to place drops (click again to change the delay),"
    , "  click Release to send the waves.  [QUIT] or Ctrl-C leaves." ]
  exitFailure

factLines :: IO [String]
factLines = do
  fs <- Platform.facts
  size <- terminalSize
  return $ ("platform: " ++ Platform.platformName)
    : map (\(k, v) -> k ++ ": " ++ v) fs
    ++ maybe [] (\(c, r) -> ["ioctl TIOCGWINSZ: " ++ show c ++ "x" ++ show r]) size

printFacts :: IO ()
printFacts = factLines >>= mapM_ putStrLn

-- * Input

data Event = Click Int Int | Quit

-- | Split complete events off the input; the rest is an unfinished
-- sequence to keep for the next read.
parseInput :: String -> ([Event], String)
parseInput s = case s of
  [] -> ([], [])
  '\ETX' : r -> Quit `cons` parseInput r            -- Ctrl-C (raw mode)
  '\ESC' : r -> case r of
    [] -> ([], s)
    "[" -> ([], s)
    '[' : '<' : body ->
      case span (\c -> isDigit c || c == ';') body of
        (_, []) -> ([], s)                            -- not finished yet
        (params, c : rest)
          | c == 'M', Just ev <- press params -> ev `cons` parseInput rest
          | c == 'M' || c == 'm' -> parseInput rest   -- release, wheel, ...
          | otherwise -> parseInput r                 -- malformed
    _ -> parseInput r
  _ : r -> parseInput r
  where
    cons e (es, rest) = (e : es, rest)
    press params = case map readMaybe (splitOn params) of
      -- Button 0 (left), not motion (32) or wheel (64).
      [Just b, Just x, Just y] | (b :: Int) .&. (3 + 32 + 64) == 0 -> Just (Click x y)
      _ -> Nothing
    splitOn str = case break (== ';') str of
      (a, []) -> [a]
      (a, _ : rest) -> a : splitOn rest

-- | Wait up to the given number of milliseconds for input; read all that is
-- there.  'Nothing' at the end of input.
readInput :: Int -> IO (Maybe String)
readInput ms = (do
  ready <- hWaitForInput stdin ms
  if ready then Just <$> drain else return (Just ""))
  `catch` \e -> if isEOFError e then return Nothing else throwIO e
  where
    drain = do
      c <- hGetChar stdin
      more <- hReady stdin `catch` \e -> if isEOFError e then return False else throwIO e
      if more then (c :) <$> drain else return [c]

-- * Screen

-- | The row with the [QUIT] button, just under the board.
quitRow :: Int
quitRow = ansiRows + 1

quitLabel :: String
quitLabel = "[QUIT]"

moveTo :: Int -> Int -> String
moveTo row col = "\ESC[" ++ show row ++ ";" ++ show col ++ "H"

tooSmall :: Maybe (Int, Int) -> Bool
tooSmall = maybe False (\(c, r) -> c < ansiCols || r < quitRow)

draw :: Maybe (Int, Int) -> [String] -> Game -> IO ()
draw size facts g = do
  if tooSmall size
    then putStr $ concat
           [ moveTo i 1 ++ "\ESC[0m" ++ l ++ "\ESC[K"
           | (i, l) <- zip [1 ..] [ "Terminal too small:"
                                  , "need " ++ show ansiCols ++ "x" ++ show quitRow
                                  , "Ctrl-C quits" ] ]
    else do
      let cols = maybe 80 fst size
          room = maybe (length facts) (\(_, r) -> r - quitRow) size
      putStr (renderAnsi g)
      putStr (moveTo quitRow 1 ++ "\ESC[0;1m" ++ quitLabel ++ "\ESC[0m\ESC[K")
      sequence_
        [ putStr (moveTo (quitRow + i) 1 ++ "\ESC[2m" ++ take cols l ++ "\ESC[0m\ESC[K")
        | (i, l) <- zip [1 ..] (take room facts) ]
  hFlush stdout

-- * The loop

play :: Int -> IO ()
play lvl = do
  tty <- isTerminal
  unless tty $ do
    hPutStrLn stderr "confluence: needs a terminal (try --facts)"
    exitFailure
  app <- appNew lvl
  facts <- factLines
  withTerminal (loop app facts)

tickNs :: Word64
tickNs = fromIntegral tickMillis * 1000000

-- | Each step: tick if the animation is due, otherwise wait for input (or
-- the next tick, or a little while to notice a resize) and handle it.
loop :: App -> [String] -> IO ()
loop app facts = go Nothing "" Nothing True
  where
    go prevSize pending deadline dirty = do
      size <- terminalSize
      let resized = size /= prevSize
      when resized $ putStr "\ESC[0m\ESC[2J"
      g <- appGame app
      when (dirty || resized) $ draw size facts g
      now <- getMonotonicTimeNSec
      case deadline of
        Just d | now >= d -> do
          more <- appTick app
          go size pending (if more then Just (d + tickNs) else Nothing) True
        _ -> do
          let waitMs = case deadline of
                Just d -> fromIntegral ((d - now) `div` 1000000) + 1
                Nothing -> 500
          -- Almost all the time is spent blocked in poll(), and the
          -- non-threaded RTS only runs the SIGINT handler thread (which
          -- throws 'UserInterrupt' here, so 'withTerminal' can clean up) at
          -- a context switch; make one.
          yield
          input <- readInput waitMs
          case input of
            Nothing -> return ()
            Just "" -> go size pending deadline False
            Just s -> do
              let (events, rest) = parseInput (pending ++ s)
              quit <- handleEvents size events
              unless quit $ do
                g' <- appGame app
                now' <- getMonotonicTimeNSec
                let deadline'
                      | not (animating g') = Nothing
                      | Just d <- deadline = Just d
                      | otherwise = Just (now' + tickNs)
                go size rest deadline' (not (null events))

    handleEvents _ [] = return False
    handleEvents size (e : es) = case e of
      Quit -> return True
      Click col row
        | tooSmall size -> handleEvents size es
        | row == quitRow && col >= 1 && col <= length quitLabel -> return True
        | Just (x, y) <- ansiToTap col row -> appTap app x y >> handleEvents size es
        | otherwise -> handleEvents size es

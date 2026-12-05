-- | A mutable app handle, shared by the GUI, web and mobile frontends.
module Confluence.App (App, appNew, appTap, appTick, appRender, appGame, tickMillis) where

import Data.IORef
import Data.Word (Word8)
import Foreign.Ptr (Ptr)
import Confluence.Game
import Confluence.Raster

newtype App = App (IORef Game)

-- | Milliseconds between animation ticks.
tickMillis :: Int
tickMillis = 120

appNew :: Int -> IO App
appNew lvl = App <$> newIORef (newGame lvl)

appTap :: App -> Int -> Int -> IO ()
appTap (App r) x y = modifyIORef' r (tap x y)

-- | Advance the animation; 'True' while it still needs ticks.
appTick :: App -> IO Bool
appTick (App r) = do
  modifyIORef' r tick
  animating <$> readIORef r

appRender :: App -> PixelFormat -> Ptr Word8 -> IO ()
appRender (App r) fmt p = readIORef r >>= renderInto fmt p

appGame :: App -> IO Game
appGame (App r) = readIORef r

-- | The browser frontend for wasm32-wasi: a reactor module whose only entry
-- point is the JSFFI export @confluenceMain@ (web/boot-wasm.js calls it after
-- @_initialize@).
--
-- It draws the game on a 360x520 @<canvas id="confluence">@ with
-- @putImageData@ straight out of the wasm memory, takes taps from
-- @pointerdown@ events and runs the release animation from @setInterval@;
-- the event handlers are Haskell closures turned into JavaScript functions by
-- @foreign import javascript "wrapper"@.  @?level=N@ in the URL picks the
-- level; otherwise it is random.
module Main (main) where

import Control.Monad (when)
import Data.IORef
import Data.Word (Word8)
import Foreign.Marshal.Alloc (mallocBytes)
import Foreign.Ptr (Ptr)
import GHC.Wasm.Prim (JSString(..), JSVal, toJSString)
import System.IO (hPutStrLn, stderr)

import Confluence.App
import Confluence.Game (animating)
import Confluence.Raster (PixelFormat(..), frameBytes)
import Confluence.Scene (screenW, screenH)
import qualified Platform

-- | @?level=N@ from the page URL, or 0.
foreign import javascript unsafe
  "const m = (typeof location !== 'undefined') ? /[?&]level=([0-9]+)/.exec(location.search || '') : null; return m ? (parseInt(m[1], 10) | 0) : 0;"
  js_urlLevel :: IO Int

-- | Find (or add) the canvas and size it to the logical screen.
foreign import javascript unsafe
  "let c = document.getElementById('confluence'); if (!c) { c = document.createElement('canvas'); c.id = 'confluence'; document.body.appendChild(c); } c.width = $1; c.height = $2; return c;"
  js_canvas :: Int -> Int -> IO JSVal

-- | Show the platform facts in @<pre id="facts">@ (added if missing).  (A
-- 'JSString' argument doesn't compile with 9.12, so pass its 'JSVal'.)
foreign import javascript unsafe
  "let e = document.getElementById('facts'); if (!e) { e = document.createElement('pre'); e.id = 'facts'; document.body.appendChild(e); } e.textContent = $1;"
  js_showFacts :: JSVal -> IO ()

-- | Copy the RGBA frame from the wasm memory to the canvas.
foreign import javascript unsafe
  "const ctx = $1.getContext('2d'); const img = ctx.createImageData($3, $4); img.data.set(new Uint8Array(__exports.memory.buffer, $2, $3 * $4 * 4)); ctx.putImageData(img, 0, 0);"
  js_blit :: JSVal -> Ptr Word8 -> Int -> Int -> IO ()

-- | A pointer event's position in canvas pixels (the canvas may be scaled
-- by CSS).
foreign import javascript unsafe
  "const r = $1.getBoundingClientRect(); return Math.floor(($2.clientX - r.left) * $1.width / r.width) | 0;"
  js_eventX :: JSVal -> JSVal -> IO Int
foreign import javascript unsafe
  "const r = $1.getBoundingClientRect(); return Math.floor(($2.clientY - r.top) * $1.height / r.height) | 0;"
  js_eventY :: JSVal -> JSVal -> IO Int

foreign import javascript unsafe
  "if ($1.preventDefault) $1.preventDefault();"
  js_preventDefault :: JSVal -> IO ()

foreign import javascript unsafe
  "$1.addEventListener('pointerdown', $2);"
  js_onPointerDown :: JSVal -> JSVal -> IO ()

foreign import javascript unsafe
  "return setInterval($1, $2) | 0;"
  js_setInterval :: JSVal -> Int -> IO Int

foreign import javascript unsafe
  "clearInterval($1);"
  js_clearInterval :: Int -> IO ()

foreign import javascript "wrapper"
  mkHandler :: (JSVal -> IO ()) -> IO JSVal

foreign import javascript "wrapper"
  mkAction :: IO () -> IO JSVal

foreign export javascript "confluenceMain" main :: IO ()

main :: IO ()
main = do
  fs <- Platform.facts
  let factLines = ("platform: " ++ Platform.platformName)
        : [ "  " ++ k ++ ": " ++ v | (k, v) <- fs ]
  mapM_ (hPutStrLn stderr) factLines
  let JSString factsVal = toJSString (unlines factLines)
  js_showFacts factsVal
  urlLevel <- js_urlLevel
  lvl <- if urlLevel >= 1 then return urlLevel
         else (\e -> 1 + fromIntegral (e `mod` 50)) <$> Platform.entropy
  run lvl

run :: Int -> IO ()
run lvl = do
  app <- appNew lvl
  canvas <- js_canvas screenW screenH
  buf <- mallocBytes frameBytes
  timer <- newIORef Nothing
  let render = do
        appRender app RGBA buf
        js_blit canvas buf screenW screenH
      stopTimer = readIORef timer >>= mapM_ js_clearInterval >> writeIORef timer Nothing
  onTick <- mkAction $ do
    more <- appTick app
    render
    when (not more) stopTimer
  onDown <- mkHandler $ \e -> do
    js_preventDefault e
    x <- js_eventX canvas e
    y <- js_eventY canvas e
    appTap app x y
    render
    anim <- animating <$> appGame app
    running <- readIORef timer
    case running of
      Nothing | anim -> do
        t <- js_setInterval onTick tickMillis
        writeIORef timer (Just t)
      _ -> return ()
  js_onPointerDown canvas onDown
  render

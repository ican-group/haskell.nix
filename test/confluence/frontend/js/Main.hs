{-# LANGUAGE JavaScriptFFI #-}
-- | The browser frontend for the GHC JavaScript backend.
--
-- In a page (web/index-js.html loads this exe's all.js) it draws the game on
-- a 360x520 @<canvas id="confluence">@ with @putImageData@, takes taps from
-- @pointerdown@ events and runs the release animation from @setInterval@.
-- @?level=N@ in the URL picks the level; otherwise it is random.
--
-- Under node (no @document@) it prints the platform facts and exits.
module Main (main) where

import Control.Monad (forM_, when)
import Data.IORef
import Data.Word (Word8)
import Foreign.Marshal.Alloc (mallocBytes)
import Foreign.Ptr (Ptr)
import GHC.JS.Foreign.Callback
import GHC.JS.Prim (JSVal, toJSString)
import System.Exit (exitSuccess)
import System.IO (BufferMode(..), hPutStrLn, hSetBuffering, stderr)
import Unsafe.Coerce (unsafeCoerce)

import Confluence.App
import Confluence.Game (animating)
import Confluence.Raster (PixelFormat(..), frameBytes)
import Confluence.Scene (screenW, screenH)
import qualified Platform

foreign import javascript unsafe
  "(() => (typeof document !== 'undefined') ? 1 : 0)"
  js_hasDom :: IO Int

-- | @?level=N@ from the page URL, or 0.
foreign import javascript unsafe
  "(() => { const m = (typeof location !== 'undefined') ? /[?&]level=([0-9]+)/.exec(location.search || '') : null; return m ? (parseInt(m[1], 10) | 0) : 0; })"
  js_urlLevel :: IO Int

-- | Find (or add) the canvas and size it to the logical screen.
foreign import javascript unsafe
  "((w, h) => { let c = document.getElementById('confluence'); if (!c) { c = document.createElement('canvas'); c.id = 'confluence'; document.body.appendChild(c); } c.width = w; c.height = h; return c; })"
  js_canvas :: Int -> Int -> IO JSVal

-- | Show the platform facts in @<pre id="facts">@ (added if missing).
foreign import javascript unsafe
  "((s) => { let e = document.getElementById('facts'); if (!e) { e = document.createElement('pre'); e.id = 'facts'; document.body.appendChild(e); } e.textContent = s; })"
  js_showFacts :: JSVal -> IO ()

-- | Copy the RGBA frame to the canvas.  A 'Ptr' reaches JavaScript as two
-- arguments: the backing byte array (its @u8@ field is a Uint8Array) and the
-- byte offset.
foreign import javascript unsafe
  "((c, buf, off, w, h) => { const ctx = c.getContext('2d'); const img = ctx.createImageData(w, h); img.data.set(buf.u8.subarray(off, off + w * h * 4)); ctx.putImageData(img, 0, 0); })"
  js_blit :: JSVal -> Ptr Word8 -> Int -> Int -> IO ()

-- | A pointer event's position in canvas pixels (the canvas may be scaled
-- by CSS).
foreign import javascript unsafe
  "((c, e) => { const r = c.getBoundingClientRect(); return Math.floor((e.clientX - r.left) * c.width / r.width) | 0; })"
  js_eventX :: JSVal -> JSVal -> IO Int
foreign import javascript unsafe
  "((c, e) => { const r = c.getBoundingClientRect(); return Math.floor((e.clientY - r.top) * c.height / r.height) | 0; })"
  js_eventY :: JSVal -> JSVal -> IO Int

foreign import javascript unsafe
  "((e) => { if (e.preventDefault) e.preventDefault(); })"
  js_preventDefault :: JSVal -> IO ()

foreign import javascript unsafe
  "((c, f) => { c.addEventListener('pointerdown', f); })"
  js_onPointerDown :: JSVal -> JSVal -> IO ()

foreign import javascript unsafe
  "((f, ms) => setInterval(f, ms) | 0)"
  js_setInterval :: JSVal -> Int -> IO Int

foreign import javascript unsafe
  "((t) => { clearInterval(t); })"
  js_clearInterval :: Int -> IO ()

-- The constructor of 'Callback' is not exported; it is a newtype of 'JSVal'.
callbackVal :: Callback a -> JSVal
callbackVal = unsafeCoerce

main :: IO ()
main = do
  fs <- Platform.facts
  let factLines = ("platform: " ++ Platform.platformName)
        : [ "  " ++ k ++ ": " ++ v | (k, v) <- fs ]
  dom <- js_hasDom
  if dom == 0
    then do
      mapM_ (hPutStrLn stderr) factLines
      putStrLn "confluence: no DOM here; open index.html in a browser to play"
      exitSuccess
    else do
      -- stderr is unbuffered, and in a browser each write is its own
      -- console message.
      hSetBuffering stderr LineBuffering
      forM_ factLines (hPutStrLn stderr)
      js_showFacts (toJSString (unlines factLines))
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
  onTick <- syncCallback ContinueAsync $ do
    more <- appTick app
    render
    when (not more) stopTimer
  onDown <- syncCallback1 ContinueAsync $ \e -> do
    js_preventDefault e
    x <- js_eventX canvas e
    y <- js_eventY canvas e
    appTap app x y
    render
    anim <- animating <$> appGame app
    running <- readIORef timer
    case running of
      Nothing | anim -> do
        t <- js_setInterval (callbackVal onTick) tickMillis
        writeIORef timer (Just t)
      _ -> return ()
  js_onPointerDown canvas (callbackVal onDown)
  render

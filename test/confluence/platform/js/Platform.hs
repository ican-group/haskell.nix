{-# LANGUAGE JavaScriptFFI #-}
-- | Platform facts for the GHC JavaScript backend, straight from the host's
-- JavaScript APIs through @foreign import javascript@.  The same code runs in
-- a browser and under node (the self-test), so each call checks what the
-- host has.
module Platform (platformName, facts, entropy) where

import Data.Word (Word32)
import GHC.JS.Prim (JSVal, fromJSString)
import Numeric (showFFloat, showHex)

platformName :: String
platformName = "js"

-- | @navigator.userAgent@ in a browser, @process.version@ under node.
foreign import javascript unsafe
  "(() => (typeof navigator !== 'undefined' && navigator.userAgent) ? navigator.userAgent : (typeof process !== 'undefined' && process.version) ? ('node ' + process.version) : 'unknown')"
  js_agent :: IO JSVal

-- | @performance.now()@: milliseconds since the page (or process) started.
foreign import javascript unsafe
  "(() => (typeof performance !== 'undefined') ? performance.now() : Date.now())"
  js_now :: IO Double

-- | @navigator.hardwareConcurrency@ (0 when the host doesn't say).
foreign import javascript unsafe
  "(() => (typeof navigator !== 'undefined' && navigator.hardwareConcurrency) ? (navigator.hardwareConcurrency | 0) : 0)"
  js_cores :: IO Int

-- | 32 bits from @crypto.getRandomValues@, as a signed 32-bit number.
foreign import javascript unsafe
  "(() => { const a = new Uint32Array(1); if (typeof crypto !== 'undefined' && crypto.getRandomValues) { crypto.getRandomValues(a); } else { a[0] = Math.floor(Math.random() * 4294967296); } return a[0] | 0; })"
  js_random :: IO Int

facts :: IO [(String, String)]
facts = do
  agent <- fromJSString <$> js_agent
  now <- js_now
  cores <- js_cores
  e <- entropy
  return
    [ ("user agent", agent)
    , ("performance.now()", showFFloat (Just 3) now " ms")
    , ("navigator.hardwareConcurrency", show cores)
    , ("crypto.getRandomValues", "0x" ++ showHex e "")
    ]

entropy :: IO Word32
entropy = fromIntegral <$> js_random

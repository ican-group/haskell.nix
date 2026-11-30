{-# LANGUAGE LambdaCase, ScopedTypeVariables #-}
-- | The git-fetch cache shared by @plan-to-nix@ and @stack-to-nix@.
--
-- This used to be two copies (@Plan2Nix.Cache@ and @Stack2nix.Cache@) that
-- drifted apart: the Plan2Nix copy stored a @NOHASH@ placeholder for empty
-- hashes so that the whitespace-delimited format still round-trips through
-- 'words', while the Stack2nix copy wrote a raw empty string (corrupting the
-- cache-file format for local packages), and only the Stack2nix copy forced
-- the reads/writes strictly.  This module keeps the union of the correct
-- behaviours: the @NOHASH@ placeholder *and* the strict IO.
module NixTools.Cache
  ( readCache
  , appendCache
  , cacheHits
  , pruneCache
  ) where

import Control.DeepSeq ((<$!!>))
import Control.Exception (IOException, SomeException(..), bracketOnError, catch, try)
import Data.Either (rights)
import Data.List (isPrefixOf)
import qualified Data.Set as Set
import System.Directory (canonicalizePath, copyPermissions, getPermissions, removeFile, renameFile, writable)
import System.FilePath (takeDirectory, takeFileName)
import System.IO (hClose, hPutStr, openTempFile)
import System.IO.Error (isDoesNotExistError)

type CacheEntry
  = ( String -- url
    , String -- rev
    , String -- subdir
    , String -- sha256
    , String -- pkgname
    , String -- nixexpr-path
    )

-- | The well-formed entries of the cache file, in file order.
readCache :: FilePath -> IO [CacheEntry]
readCache f = rights <$> readCacheLines f

-- | Every nonblank line of the cache file, in file order.  The cache is
-- advisory, so a line we cannot make sense of (a truncated one from an
-- interrupted `appendCache`) is set aside as its words instead of letting an
-- incomplete pattern match abort the whole read and throw away every other
-- entry.
readCacheLines :: FilePath -> IO [Either [String] CacheEntry]
readCacheLines f = map toEntry . filter (not . null) . map words . lines <$!!> readFile f
  where
    toEntry [ url, rev, subdir, sha256, pkgname, exprPath ]
      = Right ( url, rev, subdir, if sha256 == "NOHASH" then "" else sha256, pkgname, exprPath )
    toEntry ws = Left ws

-- When we do not need a hash (when the files are local) we store "NOHASH" instead of ""
-- in the file so that the use of `words` function in `readCache` still works.
appendCache :: FilePath -> String -> String -> String -> String -> String -> String -> IO ()
appendCache f url rev subdir sha256 pkgname exprPath = do
  appendFile f $! renderEntry ( url, rev, subdir, sha256, pkgname, exprPath )

renderEntry :: CacheEntry -> String
renderEntry ( url, rev, subdir, sha256, pkgname, exprPath )
  = unwords [ url, rev, subdir, if null sha256 then "NOHASH" else sha256, pkgname, exprPath ] ++ "\n"

-- | Rewrite the cache file keeping only the rows for the given
-- @(url, rev, subdir)@ keys (the ones the current run used), in file order.
-- Damaged rows are dropped as well, together with the rows 'cacheHits' would
-- not trust because of them.  Returns the number of rows removed (0 for a
-- missing cache file, which is left missing, and for one with nothing to
-- remove, which is not rewritten), or 'Nothing' if the cache could not be
-- read, is read-only (as 'appendCache' could not add to it either) or could
-- not be replaced: it is advisory, so that is for the caller to report, and
-- the old cache is left as it was.  The new contents go to a temporary file
-- next to the real one (through a symlink) with the same permission bits,
-- which is then renamed over it, so the file's owner, group, ACLs and hard
-- links are not kept.  There is no lock: rows another run appends while this
-- one prunes are lost, and refetched by the next run.  (Nor is it fsynced: a
-- crash at the wrong moment can leave a short cache, likewise refetched.)
pruneCache :: FilePath -> [(String, String, String)] -> IO (Maybe Int)
pruneCache f keys =
  try (readCacheLines f) >>= \case
    Left (e :: IOException)
      | isDoesNotExistError e -> return (Just 0)
      | otherwise -> return Nothing
    Right rows -> do
      let used = Set.fromList keys
          kept = keep Set.empty (reverse rows) []
          -- From the last row back, keeping the rows of the used keys that
          -- 'cacheHits' trusts: none written before a damaged row that may
          -- belong to their key.  (Keeping those would turn the miss that
          -- makes the next run refetch the key into an incomplete hit.)
          keep _ [] acc = acc
          keep distrusted (Left ws : rest) acc =
            keep (distrusted `Set.union` Set.filter (\k -> damagedFor k (Left ws)) used) rest acc
          keep distrusted (Right e@( url, rev, subdir, _, _, _ ) : rest) acc
            | k `Set.member` used && not (k `Set.member` distrusted) = keep distrusted rest (e : acc)
            | otherwise = keep distrusted rest acc
            where k = ( url, rev, subdir )
          removed = length rows - length kept
      if removed == 0
        then return (Just 0)
        else either (\(_ :: IOException) -> Nothing) (const (Just removed))
               <$> try (replace (concatMap renderEntry kept))
  where
    replace contents = do
      real <- canonicalizePath f
      canWrite <- writable <$> getPermissions real
      if not canWrite
        then ioError (userError (real ++ " is read-only"))
        else bracketOnError
          (openTempFile (takeDirectory real) (takeFileName real))
          (\(tmp, h) -> hClose h >> removeFile tmp)
          (\(tmp, h) -> do
              hPutStr h contents
              hClose h
              copyPermissions real tmp
              renameFile tmp real)

cacheHits :: FilePath -> String -> String -> String -> IO [ (String, String) ]
cacheHits f url rev subdir
  = do entries <- catch' (readCacheLines f) (const (pure []))
       -- One (url, rev, subdir) can map to several packages, so a damaged row
       -- for this key would otherwise leave a nonempty but incomplete hit list
       -- and the missing package would be silently dropped.  Only trust the
       -- rows written after the last damaged row that may belong to this key:
       -- a miss makes the caller fetch again and append the key's complete set
       -- of rows, which then supersede the damaged one.
       return [ ( pkgname, exprPath )
              | Right ( url', rev', subdir', _sha256, pkgname, exprPath ) <- afterLastDamaged entries
              , url == url'
              , rev == rev'
              , subdir == subdir' ]
  where afterLastDamaged = reverse . takeWhile (not . damagedFor (url, rev, subdir)) . reverse

catch' :: IO a -> (SomeException -> IO a) -> IO a
catch' = catch

-- | Whether a damaged row may have been cut from a row for this key.  A
-- truncated row keeps the leading words of the row it was cut from, and only
-- the last of them can be cut short.
damagedFor :: (String, String, String) -> Either [String] CacheEntry -> Bool
damagedFor (url, rev, subdir) (Left ws) =
  let n = length ws
  in and (zipWith3 (\i w k -> if i == n - 1 then w `isPrefixOf` k else w == k)
                   [0 :: Int ..] ws [url, rev, subdir])
damagedFor _ (Right _) = False

{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}

import Cabal2Nix (Src, gpd2nix)
import Control.Monad (mfilter)
import qualified Cabal2Nix hiding (gpd2nix)
import qualified Data.ByteString.Lazy as BSL
import Data.Foldable (for_)
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import Distribution.Client.DistDirLayout (DistDirLayout (..), ProjectFileKey (..))
import Distribution.Client.GlobalFlags
import Distribution.Client.HashValue (HashValue, showHashValue)
import Distribution.Client.IndexUtils.IndexState (RepoIndexState (..), headTotalIndexState, insertIndexState, lookupIndexState)
import qualified Distribution.Client.InstallPlan as InstallPlan
import Distribution.Client.NixStyleOptions (NixStyleFlags (..), defaultNixStyleFlags, nixStyleOptions)
import Distribution.Client.ProjectConfig
import Distribution.Client.ProjectOrchestration
import Distribution.Client.ProjectPlanning (ElaboratedConfiguredPackage (..), availableTargets, rebuildInstallPlan)
import Distribution.Client.Setup
import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import Distribution.Client.Types.RepoName (RepoName (..))
import Distribution.Client.Types.Repo (LocalRepo (..), RemoteRepo (..), Repo (..))
import Distribution.Client.Types.SourceRepo (SourceRepositoryPackage (..))
import Distribution.Package (pkgName)
import Distribution.PackageDescription.Parsec (parseGenericPackageDescription, runParseResult)
import Distribution.Parsec (eitherParsec)
import Distribution.Parsec.Error (showPErrorWithSource)
import Distribution.Pretty (prettyShow)
import Distribution.Simple.Command
import Distribution.Simple.Flag
import qualified Distribution.Simple.Utils as Cabal
import Distribution.Types.SourceRepo (KnownRepoType (..), RepoType (..))
import Distribution.Verbosity (Verbosity)
import qualified Distribution.Verbosity as Verbosity
import Freeze (projectFreezeConfig)
import Nix.Expr
import Nix.Pretty (prettyNix)
import Prettyprinter (Doc)
import Prettyprinter.Render.Text (hPutDoc)
import ProjectPlanOutput (writePlanExternalRepresentation)
import System.Environment (getArgs, lookupEnv)
import System.FilePath
import System.IO (IOMode (WriteMode), hClose, openFile)
import Distribution.Simple.Utils (topHandler)

main :: IO ()
main = do
  args <- getArgs
  case commandParseArgs cmdUI True args of
    CommandHelp help -> putStrLn (help "make-install-plan")
    CommandList opts -> putStrLn $ "commandList" ++ show opts
    CommandErrors errs -> putStrLn $ "commandErrors: " ++ show errs
    CommandReadyToGo (mkflags, _commandParse) ->
      let globalFlags = defaultGlobalFlags
          flags@NixStyleFlags{configFlags} = mkflags (commandDefaultFlags cmdUI)
          -- cabal 3.17: configVerbosity is now a Flag VerbosityFlags and `normal`
          -- is a VerbosityFlags; wrap it into a Verbosity for the API below.
          verbosity = Verbosity.mkVerbosity Verbosity.defaultVerbosityHandles
            (fromFlagOrDefault Verbosity.normal (configVerbosity configFlags))
          cliConfig = commandLineFlagsToProjectConfig globalFlags flags mempty
          -- cabal 3.17: topHandler now takes a predicate selecting which exceptions
          -- are "user" (friendly) exceptions; we treat none specially.
       in topHandler (const False) (installPlanAction verbosity cliConfig)

cmdUI :: CommandUI (NixStyleFlags ())
cmdUI =
  CommandUI
    { commandName = ""
    , commandSynopsis = "Makes an install-plan"
    , commandUsage = ("Usage: " ++)
    , commandDescription = Nothing
    , commandNotes = Nothing
    , commandDefaultFlags = defaultNixStyleFlags ()
    , commandOptions = nixStyleOptions (const [])
    }


-- The following is adapted from cabal-install's Distribution.Client.CmdFreeze
installPlanAction :: Verbosity -> ProjectConfig -> IO ()
installPlanAction verbosity cliConfig = do
  ProjectBaseContext{distDirLayout, cabalDirLayout, projectConfig = projectConfig0, localPackages} <-
    establishProjectBaseContext verbosity cliConfig OtherCommand
  -- Empty is the same as unset (Nix writes a null as "").
  projectConfig <- withHackageIndexState projectConfig0 . mfilter (not . null)
    <$> lookupEnv "HASKELL_NIX_HACKAGE_INDEX_STATE"

  -- The elaborated plan (source packages), not the store-improved one: plan-nix
  -- must describe every unit, whatever the planner's own store holds.
  (_improvedPlan, elaboratedPlan, elaboratedSharedConfig, totalIndexState, activeRepos) <-
    rebuildInstallPlan verbosity distDirLayout cabalDirLayout projectConfig localPackages Nothing

  -- Write plan.json
  Cabal.notice verbosity $ "Writing plan.json to " ++ distProjectCacheFile distDirLayout "plan.json"
  writePlanExternalRepresentation
    distDirLayout
    elaboratedPlan
    elaboratedSharedConfig
    (availableTargets elaboratedPlan)

  -- Write cabal.freeze
  let freezeConfig = projectFreezeConfig elaboratedPlan totalIndexState activeRepos
  writeProjectLocalFreezeConfig distDirLayout freezeConfig
  Cabal.notice verbosity $ "Wrote freeze file to " ++ distProjectFile distDirLayout ProjectFileKeyFreeze

  -- Write cabal files and their nix version
  let cabalFilesDir = distDirectory distDirLayout </> "cabal-files"
  Cabal.createDirectoryIfMissingVerbose verbosity True cabalFilesDir
  Cabal.notice verbosity $ "Writing cabal files to " ++ cabalFilesDir

  let ecps = [ecp | InstallPlan.Configured ecp <- InstallPlan.toList elaboratedPlan, not $ elabLocalToProject ecp]

  for_ ecps $
    \ElaboratedConfiguredPackage
      { elabPkgSourceId
      , elabPkgSourceLocation
      , elabPkgSourceHash
      , elabLocalToProject
      , elabPkgDescriptionOverride
      } -> do
        let nixFile = cabalFilesDir </> prettyShow (pkgName elabPkgSourceId) <.> "nix"
        for_ elabPkgDescriptionOverride $ \pkgTxt -> do
          -- In the plan we have elabPkgDescription :: PackageDescription which is the cabal file after
          -- the conditionals are resolved but gpd2nix still wants a GenericPackageDescription so we need

          let gpdText = BSL.toStrict pkgTxt
          let src = packageLocation2Src elabPkgSourceLocation elabPkgSourceHash
          let gpd = case runParseResult (parseGenericPackageDescription gpdText) of
                (_, Left (_, err)) -> error ("Failed to parse in-memory cabal file: " ++ foldMap showPErrorWithSource err)
                (_, Right desc) -> desc
          let extra = mkNonRecSet ["package-description-override" $= mkStr (T.decodeUtf8 gpdText)]
          let nix = gpd2nix elabLocalToProject Cabal2Nix.MinimalDetails (Just src) (Just extra) gpd
          writeDoc nixFile $ prettyNix nix

-- | The Hackage index-state haskell.nix plans a committed plan with (the one
-- recorded in it, from @HASKELL_NIX_HACKAGE_INDEX_STATE@), merged into the
-- project's own @index-state@: it applies only when the project leaves
-- Hackage at @HEAD@.  The project's states for other repositories (an
-- @index-state: head.hackage ...@ line, say) are kept.  It cannot be a line
-- of the project text: cabal keeps one @index-state@ value, so a later
-- @index-state:@ field for another repository replaces it whole.
withHackageIndexState :: ProjectConfig -> Maybe String -> ProjectConfig
withHackageIndexState projectConfig Nothing = projectConfig
withHackageIndexState projectConfig (Just str) =
  case lookupIndexState hackage total of
    IndexStateHead ->
      projectConfig
        { projectConfigShared =
            shared{projectConfigIndexState = Flag (insertIndexState hackage state total)}
        }
    _ -> projectConfig
 where
  shared = projectConfigShared projectConfig
  total = fromFlagOrDefault headTotalIndexState (projectConfigIndexState shared)
  hackage = RepoName "hackage.haskell.org"
  state = either (error . (("HASKELL_NIX_HACKAGE_INDEX_STATE: " ++ str ++ ": ") ++)) id (eitherParsec str)

packageLocation2Src :: PackageLocation local -> Maybe HashValue -> Cabal2Nix.Src
packageLocation2Src pkgSrcLoc pkgSrcHash = case pkgSrcLoc of
  LocalUnpackedPackage path -> Cabal2Nix.Path path
  LocalTarballPackage path -> Cabal2Nix.Path path
  RemoteTarballPackage uri _local -> Cabal2Nix.Repo (show uri) mSrcHash
  RepoTarballPackage repo _packageId _local -> case repo of
    (RepoLocalNoIndex lr _local) -> Cabal2Nix.Path (localRepoPath lr)
    (RepoRemote rr _local) -> Cabal2Nix.Repo (show $ remoteRepoURI rr) mSrcHash
    (RepoSecure rr _local) -> Cabal2Nix.Repo (show $ remoteRepoURI rr) mSrcHash
  RemoteSourceRepoPackage sourceRepoMaybe _local -> case sourceRepoMaybe of
    (SourceRepositoryPackage (KnownRepoType Git) location (Just tag) branch subdir []) ->
      Cabal2Nix.Git (T.unpack location) (T.unpack tag) (T.unpack <$> branch) subdir
    _otherCases -> error $ "Repository " <> show sourceRepoMaybe <> " not supported"
 where
  mSrcHash = showHashValue <$> pkgSrcHash

writeDoc :: FilePath -> Doc ann -> IO ()
writeDoc file doc = do
  handle <- openFile file WriteMode
  hPutDoc handle doc
  hClose handle

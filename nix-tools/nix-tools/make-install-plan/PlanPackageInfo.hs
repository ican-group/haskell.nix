{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE TypeFamilies #-}

{- | Package information haskell.nix needs that plan.json does not carry,
taken from each unit's elaborated (flag- and platform-resolved)
'PD.PackageDescription', so that haskell.nix reads nothing but plan.json.

* For every configured unit: its @build-type@, @cabal-version@, @license@,
  the pkg-config names of all its package's components
  (@pkgconfig-names@) and, for a revised Hackage @.cabal@ file, its
  @x-revision@ (@pkg-cabal-revision@).
* For every planned component: its @extra-libraries@, @frameworks@ and
  @pkgconfig-depends@.
* For a package built from a directory or a source repository (what
  haskell.nix cleans per component): the package's data, extra and
  license files (@package-files@), each planned component's source
  fields (@hs-source-dirs@, @c-sources@, ..., @main-is@), and the
  @build-depends@ of every component it declares (@component-depends@).

Lists that would be empty are left out.

'projectConfigureArgs' trims each unit's @configure-args@ to the arguments
the project's configuration supplied (see its comment).
-}
module PlanPackageInfo (
  packageInfoJ,
  componentInfoJ,
  projectConfigureArgs,
) where

import Data.List (isPrefixOf, isSuffixOf, nub, sort)
import Data.Maybe (maybeToList)
import qualified Data.Text as T
import Text.Read (readMaybe)

import Distribution.CabalSpecVersion (showCabalSpecVersion)
import Distribution.Package
import qualified Distribution.PackageDescription as PD
import Distribution.Pretty (prettyShow)
import Distribution.Types.Component (Component (..), componentBuildInfo)
import qualified Distribution.Types.Component as Component
import Distribution.Types.ComponentName
import Distribution.Types.LibraryName
import Distribution.Types.PkgconfigDependency (PkgconfigDependency (..))
import Distribution.Types.PkgconfigName (unPkgconfigName)
import Distribution.Types.UnqualComponentName (unUnqualComponentName)
import Distribution.Utils.Path (getSymbolicPath)

import Distribution.Client.Types.PackageLocation (PackageLocation (..))
import qualified Distribution.Client.Utils.Json as J
import qualified Distribution.Solver.Types.ComponentDeps as ComponentDeps

-- | Is the package built from a directory or a source repository, rather
-- than from a tarball?  (Cabal2Nix's @FullDetails@ packages.)
isSourcePackage :: PackageLocation a -> Bool
isSourcePackage = \case
  LocalUnpackedPackage _ -> True
  RemoteSourceRepoPackage _ _ -> True
  _ -> False

-- | Is the package from a repository (its `.cabal` file from the index)?
isRepoPackage :: PackageLocation a -> Bool
isRepoPackage = \case
  RepoTarballPackage{} -> True
  _ -> False

strings :: String -> [String] -> [J.Pair]
strings _ [] = []
strings k xs = [k J..= map J.String xs]

-- | The fields of a configured unit.
packageInfoJ :: PackageLocation a -> PD.PackageDescription -> [J.Pair]
packageInfoJ loc pd =
  [ "build-type" J..= J.String (prettyShow (PD.buildType pd))
  , "cabal-version" J..= J.String (showCabalSpecVersion (PD.specVersion pd))
  , "license" J..= J.String (prettyShow (PD.license pd))
  ]
    -- A Hackage metadata revision: its number, so that haskell.nix can fetch
    -- the revised `.cabal` file (`pkg-cabal-sha256` is its hash).  Only for
    -- a package from a repository, whose `.cabal` file comes from the index
    -- (the case that writes `pkg-cabal-sha256`): a local package unpacked
    -- with `cabal get` keeps the `x-revision` of the `.cabal` file it came
    -- with, but is built from its own directory.
    ++ [ "pkg-cabal-revision" J..= J.String (show n)
       | isRepoPackage loc
       , Just n <- [lookup "x-revision" (PD.customFieldsPD pd) >>= readMaybe :: Maybe Int]
       , n > 0
       ]
    -- The pkg-config names of every component the package declares, under
    -- the plan's flags, built or not (disabled tests and benchmarks,
    -- `buildable: False` components).  They are not build inputs (those are
    -- each planned component's `pkgconfig-depends`): this is what
    -- Cabal2Nix's per-package data gave before, which also covered every
    -- declared component, and the v2 builder makes a slice's pkg-config
    -- table from it.  The slice's cabal solves the whole package again, and
    -- a table that left out a component's pkg-config packages could make
    -- that solve differ from the plan's.
    ++ strings "pkgconfig-names"
      (sort (nub (concatMap (pkgconfigNames . componentBuildInfo) (PD.pkgComponents pd))))
    ++ if isSourcePackage loc
      then
        [ "package-files"
            J..= J.object
              ( strings "license-files" (map getSymbolicPath (PD.licenseFiles pd))
                  ++ ["data-dir" J..= J.String (getSymbolicPath (PD.dataDir pd))]
                  ++ strings "data-files" (map getSymbolicPath (PD.dataFiles pd))
                  ++ strings "extra-src-files" (map getSymbolicPath (PD.extraSrcFiles pd))
                  ++ strings "extra-tmp-files" (map getSymbolicPath (PD.extraTmpFiles pd))
                  ++ strings "extra-doc-files" (map getSymbolicPath (PD.extraDocFiles pd))
              )
        , "component-depends"
            J..= J.object
              [ prettyShow (Component.componentName c) J..= map J.String (dependNames (componentBuildInfo c))
              | c <- PD.pkgComponents pd
              ]
        ]
      else []

-- | The fields of a planned component (none for @setup@).
componentInfoJ :: PackageLocation a -> PD.PackageDescription -> ComponentDeps.Component -> [J.Pair]
componentInfoJ loc pd c = case componentName c >>= PD.lookupComponent pd of
  Nothing -> []
  Just comp ->
    let bi = componentBuildInfo comp
     in strings "extra-libraries" (map toStr (PD.extraLibs bi))
          ++ strings "frameworks" (map getSymbolicPath (PD.frameworks bi))
          ++ strings "pkgconfig-depends" (pkgconfigNames bi)
          ++ if isSourcePackage loc
            then
              strings "hs-source-dirs" (map getSymbolicPath (PD.hsSourceDirs bi))
                ++ strings "asm-sources" (map getSymbolicPath (PD.asmSources bi))
                ++ strings "cmm-sources" (map getSymbolicPath (PD.cmmSources bi))
                ++ strings "c-sources" (map getSymbolicPath (PD.cSources bi))
                ++ strings "cxx-sources" (map getSymbolicPath (PD.cxxSources bi))
                ++ strings "js-sources" (map getSymbolicPath (PD.jsSources bi))
                ++ strings "include-dirs" (map getSymbolicPath (PD.includeDirs bi))
                ++ strings "includes" (map getSymbolicPath (PD.includes bi))
                ++ strings "main-is" (maybeToList (mainPath comp))
            else []

-- `extra-libraries` are `String`s in Cabal 3.16 and `Text` in the
-- stable-haskell fork (3.19).
class ToStr a where toStr :: a -> String
instance ToStr T.Text where toStr = T.unpack
instance (c ~ Char) => ToStr [c] where toStr = id

pkgconfigNames :: PD.BuildInfo -> [String]
pkgconfigNames bi = [unPkgconfigName n | PkgconfigDependency n _ <- PD.pkgconfigDepends bi]

-- | @build-depends@ as Cabal2Nix names them: @pkg@ for a main library,
-- @pkg:sublib@ for a sub-library.
dependNames :: PD.BuildInfo -> [String]
dependNames bi =
  [ case l of
      LMainLibName -> unPackageName p
      LSubLibName s -> unPackageName p ++ ":" ++ unUnqualComponentName s
  | Dependency p _ libs <- PD.targetBuildDepends bi
  , l <- foldr (:) [] libs
  ]

mainPath :: Component -> Maybe FilePath
mainPath = \case
  CExe e -> Just (getSymbolicPath (PD.modulePath e))
  CTest PD.TestSuite{PD.testInterface = PD.TestSuiteExeV10 _ p} -> Just (getSymbolicPath p)
  _ -> Nothing

componentName :: ComponentDeps.Component -> Maybe ComponentName
componentName = \case
  ComponentDeps.ComponentLib -> Just (CLibName LMainLibName)
  ComponentDeps.ComponentSubLib n -> Just (CLibName (LSubLibName n))
  ComponentDeps.ComponentFLib n -> Just (CFLibName n)
  ComponentDeps.ComponentExe n -> Just (CExeName n)
  ComponentDeps.ComponentTest n -> Just (CTestName n)
  ComponentDeps.ComponentBench n -> Just (CBenchName n)
  ComponentDeps.ComponentSetup -> Nothing


{- | The @configure-args@ haskell.nix records: only what the project's
configuration chose, not what follows from the plan.

Kept: the leading @configure@, every @--enable-X@ / @--disable-X@, every
@--PROG-option=@ / @--PROG-options=@ (@--ghc-option@, @--configure-option@,
@--gcc-option@, ...), the @--extra-...=@ directories, the cabal.project
fields that take a value (@--profiling-detail=@, @--debug-info=@, ...) and a
non-empty @--program-prefix=@ / @--program-suffix=@.  These are what
haskell.nix reads (modules/install-plan/configure-args.nix, the v2
builder's @pragmasOf@ and its profiling, coverage and haddock checks).

Dropped, because each follows from the plan or the build: @--dependency=@,
@--promised-dependency=@, @--instantiate-with=@, @--cid=@, @--ipid=@,
@--flags=@ (the unit's @flags@), @--constraint=@, the install directories
(@--prefix=@, @--libdir=@, ...), @--package-db=@, @--with-PROG=@,
@--exact-configuration@, @--ghc@ and the component target.  They are about
two thirds of an unfiltered plan.json.
-}
projectConfigureArgs :: [String] -> [String]
projectConfigureArgs = filter keep
 where
  keep "configure" = True
  keep arg = case break (== '=') arg of
    ('-' : '-' : name, '=' : value) ->
      isToggle name
        || isOption name
        || "extra-" `isPrefixOf` name
        || name `elem` valuedFields
        || (name `elem` ["program-prefix", "program-suffix"] && not (null value))
    ('-' : '-' : name, "") -> isToggle name
    _ -> False
  isToggle name = "enable-" `isPrefixOf` name || "disable-" `isPrefixOf` name
  isOption name = any (`isSuffixOf` name) ["-option", "-options"]
  -- cabal.project fields Setup configure takes as @--X=value@ (the
  -- valued ones of v2-project-globals.nix's @isProjectField@).
  valuedFields =
    [ "profiling-detail"
    , "library-profiling-detail"
    , "debug-info"
    , "optimization"
    ]

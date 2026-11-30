{-# LANGUAGE CPP #-}
module AutoreconfTest (configured) where

-- | Whether the `configure` script (generated from `configure.ac`) ran
-- and its `.buildinfo` reached the library.
configured :: Bool
#ifdef AUTORECONF_TEST_CONFIGURED
configured = True
#else
configured = False
#endif

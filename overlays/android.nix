final: prev: {
  lib = prev.lib // {
    systems = prev.lib.systems // {
      examples = prev.lib.systems.examples // {
        # TODO test if this is still needed
        # Use android SDK version 26
        # aarch64-android = prev.lib.systems.examples.aarch64-android // {
        #  androidSdkVersion = "269";
        #  androidNdkVersion = "27";
        # };
      };
    };
  };
} // prev.lib.optionalAttrs prev.stdenv.hostPlatform.isAndroid ({

  # we really only want the static one.
  libiconv = (prev.libiconv.override { enableStatic = true; enableShared = false; }).overrideAttrs(old: {
    # The static archive is linked into shared objects, so its objects need PIC.
    configureFlags = (old.configureFlags or []) ++ [ "--with-pic" ];
    hardeningDisable = [ "fortify" "stackprotector" "format" ];
    # For some reason building libiconv with nixpgks android setup produces
    # LANGINFO_CODESET to be found, which is not compatible with android sdk 23;
    # so we'll patch up iconv to not include that.
    postConfigure = ''
      echo "#undef HAVE_LANGINFO_CODESET" >> libcharset/config.h
      echo "#undef HAVE_LANGINFO_CODESET" >> lib/config.h
    '';
    # my current thinking is that this is due to the android toolchain using r23, api30.
  });
  libffi = prev.libffi.overrideAttrs ( old: {
    dontDisableStatic = true;
    configureFlags = old.configureFlags ++ [ "--disable-shared" ];

    hardeningDisable = [ "fortify" "stackprotector" "format" ];
  } // prev.lib.optionalAttrs (prev.stdenv.hostPlatform.isAarch32 || prev.stdenv.hostPlatform.isAarch64) {
    # see libiconv. We want to target a lower minsdk
    postConfigure = ''
      echo "#undef HAVE_MEMFD_CREATE" >> ${prev.stdenv.hostPlatform.config}/fficonfig.h
    '';
  });
  gmp6 = (prev.gmp6.override { withStatic = true; }).overrideAttrs(old: {
    hardeningDisable = [ "fortify" "stackprotector" "format" ];
    configureFlags = old.configureFlags ++ [ "--disable-shared" ];
  });
  zlib = prev.zlib.override { shared = false; };
  # kernel tls (ktls) doesn't work with the android kernel. And will complain
  # about lots of implicitly declared functions and undeclared identifiers,
  # because the android (linux) kernel doesn't expose those.
  openssl = prev.openssl.override { static = true; enableKTLS = false; };
  
}) // prev.lib.optionalAttrs (prev.stdenv.targetPlatform.isAndroid && (!prev.stdenv.hostPlatform.useAndroidPrebuilt)) ({
  # we still need the shared libraries to link against on the platform.  GHC
  # has been neutered to not even try loading shared libs and will use dynamic ones.
  # We also link iserv against the static libs, so that we have a fully static
  # android (bionic/linux) iserv we can execute on glibc/linux.
  bionic = prev.bionic.override { enableStatic = true; enableShared = true; };
}) //
# See https://github.com/NixOS/nixpkgs/pull/385722
builtins.mapAttrs (name: ndkPkg: ndkPkg // {
  clang = ndkPkg.clang.override (oldAttrs: prev.lib.optionalAttrs (oldAttrs ? extraBuildCommands) {
    extraBuildCommands =
      let
        cmds = builtins.replaceStrings ["-target arm-linux-androideabi"] ["-target armv7a-linux-androideabi"] oldAttrs.extraBuildCommands;
        # The first capture group of `re` in `cmds`, or null.
        capture = re:
          let parts = builtins.split re cmds;
          in if builtins.length parts < 3 then null else builtins.head (builtins.elemAt parts 1);
        api = capture "-D__ANDROID_API__=([0-9]+)";
        triple = capture "-target ([^ ]+) ";
        # Clang before 13 (NDK 21 and 23 in an older nixpkgs) predefines
        # `__ANDROID_API__` as the plain number for a versioned target, so
        # the definitions below would clash with it.  Those NDKs accept an
        # unversioned target, so leave them as they were.
        clangDefinesMinSdk =
          builtins.compareVersions (ndkPkg.binaries.version or "0") "24" >= 0;
        # Clang uses native ELF TLS for an Android target at API 29 or above
        # and emulated TLS below it, and an unversioned target counts as
        # below.  GHC's RTS linker cannot load native TLS (aarch64 TLSDESC
        # relocations), so Template Haskell code that loads such an object
        # fails: th-dlls' libsodium ("Symbol stream has null address").
        # Keep emulated TLS, as before the target had an API level.
        emulatedTls = api != null && prev.lib.toInt api >= 29;
      in
        # NDK 30's <sys/cdefs.h> rejects a target without an API level
        # ("Unversioned target triples are not supported!"), and nixpkgs'
        # wrapper passes `-target aarch64-linux-android`.  Put the API level
        # in the target, as the NDK's own `aarch64-linux-android21-clang`
        # wrappers do.  Clang then predefines
        #   #define __ANDROID_API__ __ANDROID_MIN_SDK_VERSION__
        #   #define __ANDROID_MIN_SDK_VERSION__ <api>
        # and the `-D__ANDROID_API__=<api>` that both this wrapper and
        # cc-wrapper add redefines it differently (-Wmacro-redefined, which
        # fails `-Werror` configure checks such as GHC's -fwrapv one).  The
        # macros must still be passed on the command line, as GHC runs its
        # Haskell CPP with `-undef`, which drops clang's predefines.  So
        # replace them with exactly clang's definitions: an identical
        # redefinition is no warning.  cc-wrapper runs extraBuildCommands
        # after writing cc-cflags.
        if api == null || triple == null || !clangDefinesMinSdk
          then cmds
          else builtins.replaceStrings
            [ "-target ${triple} " ]
            [ "-target ${triple}${api} " ]
            cmds + ''
              sed -i 's/ *-D__ANDROID_API__=[0-9]*//g' $out/nix-support/cc-cflags
              echo " -D__ANDROID_MIN_SDK_VERSION__=${api} -D__ANDROID_API__=__ANDROID_MIN_SDK_VERSION__" >> $out/nix-support/cc-cflags
            '' + prev.lib.optionalString emulatedTls ''
              echo " -femulated-tls" >> $out/nix-support/cc-cflags
            '';
  });
}) {
  inherit (prev)
    androidndkPkgs
    androidndkPkgs_21
    androidndkPkgs_23
    androidndkPkgs_23b
    androidndkPkgs_24
    androidndkPkgs_25
    androidndkPkgs_26
    androidndkPkgs_30;
}

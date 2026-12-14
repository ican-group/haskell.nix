# The defaults of the package options that depend on the rest of the
# package's config, or on which of its options are defined.  package.nix
# uses them for those options, and modules/plan.nix for the packages it
# makes from the plan without a submodule (see `rawPackage` there).
#
# `config` is the package's config and `isDefined` tells whether the
# package option at a path (for example `[ "sha256" ]`) is defined.
{ pkgs, haskellLib }:
{ config, isDefined }:
{
  package.identifier.id = "${config.package.identifier.name}-${config.package.identifier.version}";
  # `isLocal` first: other packages' sources are not looked at.
  package.autoreconf = config.package.isLocal
    && config.package.buildType == "Configure"
    && config.src != null
    && haskellLib.sourceNeedsAutoreconf config.src;
  name = "${config.package.identifier.name}-${config.package.identifier.version}";
  hasPackageDefinition = isDefined [ "package" "identifier" "name" ];
  src =
    if isDefined [ "package" "identifier" "name" ] && isDefined [ "package" "identifier" "version" ] && isDefined [ "sha256" ]
      then pkgs.fetchurl {
        url = "mirror://hackage/${config.name}.tar.gz";
        inherit (config) sha256;
      }
      else null;
}

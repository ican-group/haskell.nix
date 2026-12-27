let
  spdx = import ./parser.nix;
in pkgs:
with builtins;
let
  # For better performance these are not in the
  # let block below (probably helps by increasing
  # the sharing)
  license-map = import ../cabal-licenses.nix pkgs;
  otherLicenseWarning = lic:
    trace "WARNING: license \"${lic}\" not found"
          license-map.LicenseRef-OtherLicense;
  inherit (pkgs.lib) licenses;
  # nixpkgs' license expressions (`lib.licenses.OR` and friends, which nixpkgs
  # 26.05 has).  A list in `meta.license` is read by check-meta as licenses
  # that all apply, so it cannot say that a package may be used under either
  # of two licenses: `MIT OR LicenseRef-commercial` would be unfree.
  hasExpressions = licenses ? OR && licenses ? AND && licenses ? WITH && licenses ? PLUS;

  # `GPL-2.0+` and the like are ids of their own in the SPDX list (deprecated
  # ones); any other `+` needs nixpkgs' PLUS.
  spdxId = l: if l.plus && license-map ? "${l.id}+" then "${l.id}+" else l.id;
  needsPlus = l: l.plus && !(license-map ? "${l.id}+");

  # A license as an operand of a nixpkgs license expression.  `licenseType`
  # marks it as a single license, and check-meta asks each one for `free`,
  # `redistributable` and `deprecated`.  A license with no `free` (NONE, or
  # an id not in the SPDX list) is not free, as check-meta takes it in a
  # list.  An unknown id is kept, so `lib.licenses.toSPDX` gives the
  # expression back.
  simpleLicense = id:
    let lic = license-map.${id} or (trace "WARNING: license \"${id}\" not found" {
          spdxId = id;
          shortName = id;
          fullName = id;
        });
    in lic // rec {
      licenseType = "simple";
      free = lic.free or false;
      redistributable = lic.redistributable or free;
      deprecated = lic.deprecated or false;
    };
  # An exception only adds permissions, so it does not make a license unfree.
  exception = id: {
    licenseType = "simple";
    spdxId = id;
    shortName = id;
    fullName = id;
    url = "https://spdx.org/licenses/${id}.html";
    free = true;
    redistributable = true;
    deprecated = false;
  };
  toLicense = l:
    if needsPlus l
      then licenses.PLUS (simpleLicense l.id)
      else simpleLicense (spdxId l);
  toExpression = e:
    if e ? operator
      then (if e.operator == "AND" then licenses.AND else licenses.OR)
             (map toExpression e.operands)
    else if e ? exception
      then licenses.WITH (toLicense e.license) (exception e.exception)
    else toLicense e;

  # Every license in an expression (without nixpkgs' license expressions).
  idsOf = e:
    if e ? operator then concatMap idsOf e.operands
    else if e ? exception then idsOf e.license
    else [ (if e.plus then "${e.id}+" else e.id) ];
  licenseList = e:
    map (lic: license-map.${lic} or (otherLicenseWarning lic))
        (pkgs.lib.unique (idsOf e));
in license:
let
  expression = spdx.expression license;
in if expression == null
   then otherLicenseWarning license
   # A single license is a one element list, as it always was.
   else if !hasExpressions || (expression ? id && !(needsPlus expression))
   then licenseList expression
   else toExpression expression

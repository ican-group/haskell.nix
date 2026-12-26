pkgs: let baseurl = "https://github.com/ican-group/haskell.nix/releases/download/nix-tools-0.4.7/"; in {
  aarch64-darwin = pkgs.fetchurl { 
     name = "aarch64-darwin-nix-tools-static";
     url = "${baseurl}aarch64-darwin-nix-tools-static.zip";
     sha256 = "sha256-52YVL63DvAS/S9NHiKIrpVnKHdB5uX9eiBNF4tgSO64=";
  };
  x86_64-darwin = pkgs.fetchurl { 
     name = "x86_64-darwin-nix-tools-static";
     url = "${baseurl}x86_64-darwin-nix-tools-static.zip";
     sha256 = "sha256-WRudOoU17iLCi0iOX3QN2iPwZlMdU7RRVj1i3nYwf7M=";
  };
  aarch64-linux = pkgs.fetchurl { 
     name = "aarch64-linux-nix-tools-static";
     url = "${baseurl}aarch64-linux-nix-tools-static.zip";
     sha256 = "sha256-Y1tCB4Fm2sjsKSxvLDnztrU6iRgTn8EBQH2TETii/KA=";
  };
  x86_64-linux = pkgs.fetchurl { 
     name = "x86_64-linux-nix-tools-static";
     url = "${baseurl}x86_64-linux-nix-tools-static.zip";
     sha256 = "sha256-zH6v2wphqMC/7YcPiOCDsHCUY7+muOzSZ8QesBdbess=";
  };
}

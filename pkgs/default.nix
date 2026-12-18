{
  pkgs ? import <nixpkgs> { },
}:

let
  libarib25 = pkgs.callPackage ./libarib25 { };
in
{
  fosi = pkgs.callPackage ./fosi { };
  obscura = pkgs.callPackage ./obscura { };
  hermes-claude-code-plugin = pkgs.callPackage ./hermes-claude-code-plugin { };
  hermes-family-inventory-plugin = pkgs.callPackage ./hermes-family-inventory-plugin { };
  hermes-daily-podcast-plugin = pkgs.callPackage ./hermes-daily-podcast-plugin { };
  plamo-html = pkgs.callPackage ./plamo-html { };
  kindle-export = pkgs.callPackage ./kindle-export { };
  hermes-goldpoint-plugin = pkgs.callPackage ./hermes-goldpoint-plugin { };
  lsec2 = pkgs.callPackage ./lsec2 { };
  berkeley-mono = pkgs.callPackage ./font-berkeley-mono { };
  berkeley-mono-nerdfonts = pkgs.callPackage ./font-berkeley-mono-nerdfonts { };
  sf-mono = pkgs.callPackage ./font-sf-mono { };
  sf-mono-nerdfonts = pkgs.callPackage ./font-sf-mono-nerdfonts { };
  ibm-plex-sans = pkgs.callPackage ./font-ibm-plex-sans { };
  moralerspace-hw-nerdfonts = pkgs.callPackage ./font-moralerspace-hw-nerdfonts { };
  macskk = pkgs.callPackage ./macskk { };

  # TV recording packages
  inherit libarib25;
  recpt1 = pkgs.callPackage ./recpt1 { inherit libarib25; };
  it930x-firmware = pkgs.callPackage ./it930x-firmware { };
  epgstation-scripts = pkgs.callPackage ./epgstation-scripts { };
}

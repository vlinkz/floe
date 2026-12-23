{
  pkgs ? import (import ../../npins).nixos-unstable { },
}:
let
  floe-builder = pkgs.callPackage ../../builder { };
in
pkgs.mkShellNoCC {
  packages = [
    floe-builder
    (pkgs.callPackage ../push-cache.nix { })
    pkgs.s5cmd
    pkgs.jq
  ];
}

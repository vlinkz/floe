{
  pkgs,
  buildsDir ? ../builds,
}:

let
  inherit (pkgs) lib;
  system = pkgs.stdenv.hostPlatform.system;

  storePath =
    path:
    builtins.appendContext path {
      ${path} = {
        path = true;
      };
    };

  buildsEntries = if builtins.pathExists buildsDir then builtins.readDir buildsDir else { };
  appDirs = lib.filterAttrs (_: type: type == "directory") buildsEntries;

  loadShard =
    id:
    let
      path = buildsDir + "/${id}/${system}.json";
    in
    if builtins.pathExists path then builtins.fromJSON (builtins.readFile path) else null;

  buildable = lib.filterAttrs (_: v: v != null) (builtins.mapAttrs (id: _: loadShard id) appDirs);

  evalUpstream = import ./upstream.nix { inherit lib; };
  trim = import ../builder/src/wrappers/trim.nix;
  pinnedPkgs = import (import ../npins).nixos-unstable { inherit system; };

  # nixpkgs derives meta.unfree from the license, so the recorded flag has to be
  # part of it.
  licenseFor =
    shard:
    let
      spdx = shard.metadata.license or null;
    in
    if shard.unfree or false || lib.hasPrefix "LicenseRef-proprietary" (toString spdx) then
      lib.licenses.unfree
    else if spdx == null then
      null
    else
      lib.getLicenseFromSpdxIdOr spdx {
        shortName = spdx;
        fullName = spdx;
      };

  mkApp =
    id: shard:
    let
      closure = storePath shard.storePath;
      md = shard.metadata or { };
      license = licenseFor shard;

      upstream = evalUpstream shard;
      ops = shard.wrappers.trim or [ ];
      source =
        if ops == [ ] then
          upstream
        else
          trim {
            pkgs = pinnedPkgs;
            inherit upstream;
            inherit (shard) mainProgram;
            strip = builtins.elem "strip-binaries" ops;
            scrubToolchain = builtins.elem "scrub-toolchain:rust" ops;
          };
      fromSource =
        if source.outPath == shard.storePath then
          source
        else
          throw "${id}: source build gives ${source.outPath}, expected ${shard.storePath}";

      siblingShards = lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".json" name) (
        builtins.readDir (buildsDir + "/${id}")
      );
      platforms = map (n: lib.removeSuffix ".json" n) (builtins.attrNames siblingShards);

      meta = {
        mainProgram = shard.mainProgram;
        inherit platforms;
      }
      // lib.optionalAttrs (md ? summary) { description = md.summary; }
      // lib.optionalAttrs (md ? longDescription) { longDescription = md.longDescription; }
      // lib.optionalAttrs (md ? homepage) { homepage = md.homepage; }
      // lib.optionalAttrs (license != null) { inherit license; };
    in
    pkgs.runCommand id
      {
        inherit meta;
        version = shard.version;
        passthru = { inherit fromSource upstream; };
      }
      ''
        ln -s ${closure} $out
      '';

in
builtins.mapAttrs mkApp buildable

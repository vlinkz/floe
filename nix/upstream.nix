# Evaluate the locked upstream package that a build record came from.
{ lib }:

shard:
let
  inherit (shard) source;

  importFile =
    file:
    import (
      builtins.fetchTarball {
        inherit (source) url;
        sha256 = source.hash;
      }
      + "/${file}"
    );

  root =
    {
      flake = builtins.getFlake source.lockedUrl;
      nilla = importFile source.projectFile;
      legacy = importFile source.entry { };
    }
    .${source.kind};

  package = lib.getAttrFromPath (lib.splitString "." shard.attr) root;
  outputs = [ package ] ++ map (name: package.${name}) (package.outputs or [ ]);
  expected = (shard.upstream or shard).storePath;
in
lib.findFirst (
  output: output.outPath == expected
) (throw "${shard.appId}: upstream builds ${package.outPath}, expected ${expected}") outputs

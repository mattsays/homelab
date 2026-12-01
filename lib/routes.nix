# Every Caddy route declared next to a service, merged.
#
# Read by the caddy host (to build the vhosts) and by the dns host (to build the
# CNAMEs of those names towards net.puccia.org), so the two cannot disagree.
{ lib, topology }:
let
  file = name: ../hosts + "/${name}/routes.nix";
  withRoutes = lib.filter (name: builtins.pathExists (file name)) (
    builtins.attrNames topology.hosts
  );
in
lib.foldl' (acc: name: acc // import (file name)) { } withRoutes

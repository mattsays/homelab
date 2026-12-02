# Where each secret goes, collected from the services.
#
# Every host may ship a hosts/<name>/secrets.nix holding a list of targets:
# which value from the encrypted store, into which file, with which owner and
# mode, and which units to restart. A host without one contributes nothing.
#
# This file describes only *targets*. The values live encrypted in
# secrets/homelab.yaml and never in here.
{ lib, topology }:
let
  file = name: ../hosts + "/${name}/secrets.nix";
  withSecrets = lib.filter (name: builtins.pathExists (file name)) (
    builtins.attrNames topology.hosts
  );
in
builtins.listToAttrs (
  map (name: {
    inherit name;
    value = import (file name);
  }) withSecrets
)

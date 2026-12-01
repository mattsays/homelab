# deploy-rs nodes, generated from topology so an address is written once.
{
  self,
  lib,
  deploy-rs,
  topology,
}:
{
  sshUser = "root";
  user = "root";

  # If the new generation does not come up, deploy-rs puts the previous one
  # back. It watches the *activation*, not the application: scripts/deploy.sh
  # adds the health check on top.
  autoRollback = true;
  magicRollback = true;

  # Build on the workstation (which has the x86_64 builder), copy the closure.
  remoteBuild = false;

  nodes = lib.mapAttrs (name: host: {
    hostname = host.ip;

    # A rebuilt container comes with a new SSH host key. Strict checking would
    # refuse to deploy to it forever; accept-new trusts the first key and keeps
    # guarding against changes afterwards.
    sshOpts = [
      "-o"
      "StrictHostKeyChecking=accept-new"
    ];
    profiles.system = {
      user = "root";
      path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.${name};
    };
  }) topology.hosts;
}
